# Runbook : banc de stress et autoscaling Docker (phase 14)

## Rôle

Le banc permet de stresser l'infrastructure depuis une page web. On y voit en temps réel les conteneurs Docker que l'autoscaler crée puis supprime selon le débit mesuré par Prometheus.

| Élément | Valeur |
|---|---|
| CT | `stress-01`, CTID 142, `10.10.10.142`, 4 vCPU, 1,5 Go, Docker (`nesting=1,keyctl=1`) |
| URL | `https://stress.nexicloud.sio` (HAProxy, réseau maison et réseau interne uniquement, 403 ailleurs) |
| Compte | `admin`. Le mot de passe est `vault_stress_console_password` dans le vault (et dans Passbolt une fois la phase 13.3 faite). |
| Code | `docker/stress/` (images), rôle `ansible/roles/stress_bench`, playbook `ansible/playbooks/stress.yml` |
| Test | `tests/phase-14.sh` |

## Architecture

```mermaid
flowchart LR
  navigateur["Navigateur (LAN)"] -->|HTTPS 443| haproxy["HAProxy (VIP .110)"]
  haproxy -->|":8000"| console
  subgraph stress-01
    console["console (aiohttp)<br/>générateur + autoscaler + SSE"]
    traefik["Traefik<br/>:80 workers, :8082 métriques"]
    w1["worker 1"]; w2["worker 2"]; wn["worker n"]
    console -->|"GET /work"| traefik
    traefik --> w1 & w2 & wn
    console -->|"API Docker (socket)<br/>create / stop"| docker[(dockerd)]
  end
  prometheus["Prometheus (monitor-01)"] -->|"scrape 5 s :8082"| traefik
  console -->|"PromQL /api/v1/query"| prometheus
```

- **Workers** (`docker/stress/worker`). Chaque requête `GET /work?ms=N` consomme N ms de temps CPU. Chaque conteneur est limité à **0,25 CPU** et 64 Mo, en lecture seule, sans capacités, avec `no-new-privileges`.
  - Au-delà de **8 requêtes simultanées**, le worker répond aussitôt 503 : c'est du délestage. La surcharge apparaît ainsi comme des erreurs, et le conteneur reste sain.
  - Le healthcheck Docker tourne toutes les 2 s (toutes les secondes au démarrage). Il ne lance pas de processus Python, dont le démarrage consommerait le même quota de CPU : il contrôle un battement de cœur et un drapeau de drain dans `/dev/shm`.
- **Traefik** ne route que vers les conteneurs *healthy* qui portent le label `nexicloud.stress=worker`. Un middleware `retry` (2 tentatives) masque les erreurs pendant un drain.
- **Console** (`docker/stress/console`). Un seul processus asyncio fait trois boucles :
  1. le **générateur de charge**, qui suit un profil (palier, rampe, pic ×5, vagues) ;
  2. l'**autoscaler**, toutes les 4 s : `réplicas = ceil(débit reçu par Traefik / cible par réplica)`, borné par min et max. Le signal est la *demande* (toutes les requêtes reçues), pas le seul débit réussi, qui s'effondre quand les workers saturent. La montée est immédiate. La descente n'a lieu qu'après le *délai de réduction*. Le conteneur reçoit alors SIGTERM et son healthcheck échoue, donc il sort de Traefik. Il sert encore 10 s, puis s'arrête et est supprimé (`AutoRemove`) ;
  3. l'**état temps réel**, poussé chaque seconde à la page en SSE : événements Docker, stats des conteneurs et séries Prometheus.

### Requêtes PromQL utilisées

| Mesure | Requête |
|---|---|
| Débit reçu (signal de l'autoscaler) | `sum(rate(traefik_entrypoint_requests_total{entrypoint="web"}[20s]))` |
| Débit réussi | `sum(rate(traefik_service_requests_total{service="workers@docker",code=~"2.."}[20s]))` |
| Erreurs | débit reçu filtré sur `code!~"2.."` (503 de délestage, 502/504) |
| Latence p95 | `histogram_quantile(0.95, sum by (le) (rate(traefik_service_request_duration_seconds_bucket{service="workers@docker"}[20s])))` |
| CPU / RAM du CT | `node_cpu_seconds_total` et `node_memory_*` (instance `stress-01`) |
| Garde RAM du node | `node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes` (instance `pve`) |

## Garde-fous

- Plafonds appliqués côté serveur, quoi que la page envoie : 12 réplicas (12 × 0,25 CPU, il reste 1 vCPU pour la console et Traefik), 1 000 req/s, 900 s par test, 200 ms de CPU par requête.
- **RAM du node** : un test est refusé, et un test en cours est arrêté, si la RAM disponible du node Proxmox passe sous 15 % (règle de `CLAUDE.md`).
- La console demande un mot de passe (Basic auth, derrière TLS). Les POST n'acceptent que du `application/json`, ce qu'un formulaire d'un autre site ne peut pas envoyer : c'est la protection contre le CSRF.
- Pare-feu (`ansible/group_vars/stress.yml`) : le port 8000 (console) est réservé aux load-balancers, le port 8082 (métriques) à `monitor-01`. Le port 80 de Traefik n'est pas publié : seule la console l'atteint, par le réseau Docker interne.
- La console a accès au socket Docker, ce qui équivaut à root sur le CT. C'est acceptable parce que le CT est isolé, ne porte aucune donnée, et que la console n'est joignable que depuis le LAN avec mot de passe. En production, on utiliserait un orchestrateur, par exemple Kubernetes avec HPA ou Nomad.

## Utilisation

1. Ouvrir `https://stress.nexicloud.sio` depuis le réseau maison (la CA interne doit être importée dans le navigateur) et se connecter avec `admin`.
2. **Test de charge** : choisir un profil, le débit max, la durée et le CPU par requête, puis cliquer sur *Lancer*.
3. **Autoscaler** : en mode automatique, régler min, max, la cible en req/s par réplica et le délai de réduction. En mode manuel, fixer directement le nombre de réplicas.
4. Ce qu'on observe :
   - les cartes de conteneurs passent par les états *démarrage*, *prêt*, *drain* puis *supprimé* ;
   - les courbes comparent la cible du générateur et le débit servi selon Prometheus. Le débit mesuré a 10 à 20 s de retard, à cause du scrape et de la fenêtre `rate` ;
   - au-delà de la capacité (≈ 0,25 CPU ÷ CPU par requête, par réplica), la latence p95 monte et des 5xx apparaissent.

Capacité d'un réplica ≈ `CPU alloué ÷ (CPU par requête + ~1,5 ms de surcoût Python)`. Mesures sur un worker seul à 150 req/s (2026-11-30) :

| CPU du worker | 20 ms/requête | 5 ms/requête | 2 ms/requête |
|---|---|---|---|
| **0,25 (réglage retenu)** | 10 req/s | 32 req/s | **89 req/s** |
| 0,5 | 20 req/s | 85 req/s | 147 req/s |
| 1,0 | 44 req/s | 143 req/s | 148 req/s |

Réglage par défaut (choix du client, 2026-11-30) : **0,25 CPU par worker, 12 workers au plus**, 2 ms de CPU par requête, soit environ 90 req/s par worker et environ 1 000 req/s au total. On a plus de conteneurs, plus petits. La cible de l'autoscaler est de 60 req/s par réplica (environ 65 % de la capacité). Un réglage à 0,5 CPU et 6 workers donnait 150 req/s par worker pour le même total.

Démonstration validée le 2026-11-30 (0,25 CPU, rampe jusqu'à 700 req/s sur 120 s) : montée de 1 à **12 réplicas**. En fin de rampe, 694 req/s sont reçues, 100 % en 2xx, avec un p95 ≈ 90 ms et un CPU du CT ≈ 63 %. Pendant la montée, il y a quelques erreurs et un worker temporairement « malade » : la rampe va plus vite que l'autoscaler (10 à 20 s de délai Prometheus, plus le démarrage d'un conteneur). Pour les éviter, il faut une rampe plus lente ou une cible plus basse (50).

La page affiche la **capacité estimée** du réglage choisi, et un avertissement si le débit demandé ou la cible par réplica la dépasse.

⚠️ À 700-750 req/s, la charge du node Proxmox atteint 10 à 12 pour 8 vCPU, car le générateur, Traefik et les workers partagent le node avec les 18 CT. Garder ces paliers courts (une minute) et éviter de les lancer pendant les sauvegardes de la nuit.

Pour voir la saturation, il suffit de passer le CPU par requête à 20 ms : chaque worker tombe à environ 20 req/s, puis viennent les 503 de délestage et la latence en hausse.

## Exploitation

```bash
# État de la pile et des workers
pct exec 142 -- /opt/stress/stress.sh compose ps
pct exec 142 -- /opt/stress/stress.sh workers
# Journaux de la console
pct exec 142 -- /opt/stress/stress.sh compose logs --tail 50 console
# Supprimer tous les workers (la console recrée le minimum)
pct exec 142 -- /opt/stress/stress.sh reset
# Redéployer (idempotent ; une modification de docker/stress reconstruit l'image)
infra/proxmox/ansible.sh ansible-playbook playbooks/stress.yml
```

Les images sont taguées par l'empreinte de leurs sources. Une modification de `docker/stress/` reconstruit donc uniquement l'image concernée. Les workers déjà lancés gardent leur image, et les nouveaux prennent la nouvelle.

## Dépannage

| Symptôme | Cause probable | Action |
|---|---|---|
| Pastille « Prometheus injoignable » | règle 9090 sur `monitor-01`, ou Prometheus arrêté | `tests/phase-08.sh` ; vérifier `ansible/group_vars/monitoring.yml` |
| Débit mesuré à « – » | job `traefik_stress` down (sans requête, le débit vaut 0) | `up{job="traefik_stress"}` dans Prometheus |
| Les réplicas ne montent pas | mode manuel, ou max atteint | panneau Autoscaler |
| Page injoignable après un test au-delà de la capacité | Traefik saturé (connexions CLOSE-WAIT) ; corrigé par les délais Traefik du 2026-11-30 | `pct exec 142 -- /opt/stress/stress.sh compose restart traefik` |
| 502 / 504 en rafale | CPU du CT saturé (4 vCPU pour la console, Traefik et les workers) | baisser le débit ou le CPU par requête |
| « test refusé : RAM du node » | RAM disponible du node < 15 % | libérer de la RAM, voir `docs/blocages.md` |
