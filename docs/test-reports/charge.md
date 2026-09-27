# Rapport de montée en charge : site Corporate (tâche 10.3)

Date : 2026-09-27. Script : `tests/load/charge.sh` (rejouable), données brutes : `docs/test-reports/charge/*.csv`.

## Synthèse

| Mesure | Avant scale-out (3 backends) | Après scale-out (4 backends) |
|---|---|---|
| Débit maximal | **≈ 845 req/s** | **≈ 845 req/s** |
| Latence p95 à 50 / 100 / 200 utilisateurs | 100 / 210 / 610 ms | 100 / 200 / 640 ms |
| Taux d'erreurs | **0 %** (152 000 requêtes) | **0 %** (152 000 requêtes) |
| CPU des backends Nginx (somme) | 0,18 vCPU | 0,19 vCPU |
| Répartition | round-robin exact : 1/3 chacun | round-robin exact : 1/4 chacun, `corp-web-04` compris |

**Conclusion** : l'infrastructure encaisse 200 utilisateurs simultanés sans aucune erreur. Mais **le scale-out des backends ne change ni le débit ni la latence**, parce que les backends ne sont pas le goulot d'étranglement : servir une page statique ne leur coûte presque rien (0,18 vCPU pour 845 req/s). Le coût est dans le **TLS** : chaque requête ouvre une nouvelle connexion HTTPS, donc une poignée de main. Il se paie sur le load-balancer actif (≈ 0,78 vCPU sur 1) et surtout chez le client de test. Le scale-out des backends reste utile pour la **haute disponibilité** (phase 4) et pour les pages dynamiques (boutique), pas pour le site Corporate statique.

**Rapporté au besoin** (600 000 visiteurs uniques par jour, cahier des charges) : cela fait 7 visiteurs par seconde en moyenne, et environ 70 par seconde en pic, en comptant un facteur 10. À 2 requêtes par visite (page et feuille de style), il faut tenir environ 140 req/s en pointe. Le PoC en sert **845 avec un p95 de 100 ms**, soit 6 fois le besoin, sur un seul node virtualisé.

## Méthode

- **Charge** : `siege -b -c <N> -t 60S https://www.nexicloud.sio/` depuis `test-01`, avec N = 50, 100 puis 200 utilisateurs, et 20 s de pause entre deux paliers. Mode *benchmark*, sans temps de réflexion entre les requêtes : chaque utilisateur enchaîne les requêtes, ce qui est bien plus agressif que 200 vrais visiteurs. Comme un navigateur, `siege` récupère aussi les ressources de la page (`style.css`). Il ouvre une connexion par requête (`connection = close`), le cas le plus coûteux pour le TLS.
- **Cible** : la VIP `10.10.10.110`, en HTTPS, via HAProxy. Pour chaque palier, le script mesure :
  - la latence côté client (une ligne par requête en mode verbeux de `siege`, résolution de 10 ms) ;
  - les codes HTTP et les échecs de connexion ;
  - le CPU consommé par chaque CT (compteurs cgroup du host, en vCPU moyens sur le palier) ;
  - la RAM disponible du node ;
  - la répartition réelle entre backends (compteurs HAProxy).
- **Avant / après** : « avant » met `corp-web-04` en maintenance par l'API d'exécution de HAProxy, ce qui reproduit l'état antérieur au scale-out de la tâche 4.3. « Après » le remet en service.
- **Exclusions** (critère de la tâche) : pendant le test, `test-01` est exempté **à chaud** de la limitation de débit HAProxy et de fail2ban. Sans ça, il serait banni en quelques secondes, comme le montre le test 10.2. Rien n'est modifié dans la configuration, et le piège de sortie du script rétablit tout. C'est vérifié : IP de nouveau limitée, `corp-web-04` en service, `test-01` revenu à 1 vCPU.
- **RAM** : la RAM disponible du node est restée entre 59 et 61 %, loin du seuil d'arrêt de 15 % (`CLAUDE.md`).

## Résultats (client à 4 vCPU)

| Scénario | Utilisateurs | Requêtes | Débit (req/s) | p50 | **p95** | p99 | Max | Erreurs | CPU client | CPU backends | CPU LB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Avant (3) | 50 | 50 330 | 838,8 | 50 ms | **100 ms** | 140 ms | 260 ms | 0 % | 2,94 | 0,18 | 0,77 |
| Avant (3) | 100 | 50 770 | 846,1 | 110 ms | **210 ms** | 320 ms | 1 180 ms | 0 % | 2,94 | 0,18 | 0,78 |
| Avant (3) | 200 | 50 660 | 844,3 | 180 ms | **610 ms** | 1 200 ms | 2 900 ms | 0 % | 2,95 | 0,18 | 0,78 |
| Après (4) | 50 | 50 656 | 844,2 | 50 ms | **100 ms** | 140 ms | 280 ms | 0 % | 2,95 | 0,19 | 0,78 |
| Après (4) | 100 | 50 500 | 841,6 | 110 ms | **200 ms** | 310 ms | 730 ms | 0 % | 2,96 | 0,19 | 0,80 |
| Après (4) | 200 | 51 026 | 850,4 | 180 ms | **640 ms** | 1 100 ms | 2 710 ms | 0 % | 2,96 | 0,19 | 0,79 |

CPU en vCPU moyens sur les 60 s. « CPU LB » est la somme des deux load-balancers, dont le passif est quasi nul.

![Débit](charge/debit.svg)

![Latence p95](charge/latence-p95.svg)

![CPU des backends](charge/cpu-backends.svg)

![CPU du client](charge/cpu-client.svg)

Le débit est plat dès 50 utilisateurs : le système est déjà à sa capacité maximale, et ajouter des utilisateurs ne fait qu'allonger la file d'attente. D'où la latence qui double à chaque doublement du nombre d'utilisateurs, avec un débit constant (loi de Little : 200 utilisateurs / 845 req/s ≈ 240 ms de temps de réponse moyen).

## Premier essai : client à 1 vCPU (écarté)

Le premier essai, avec `test-01` tel quel (1 vCPU), mesurait **le client, pas l'infrastructure** : `siege` utilisait 0,98 vCPU sur 1 dans tous les paliers, et le débit plafonnait à environ 312 req/s pendant que les backends consommaient 0,09 vCPU. Ces données sont conservées dans `charge/results-client-1vcpu.csv`, avec leurs graphiques dans `charge/client-1vcpu/`. Pour la série retenue, le script donne 4 vCPU à `test-01` le temps du test (variable `CLIENT_CORES`), puis rétablit sa configuration.

Même à 4 vCPU, le client reste le plus gros consommateur : 2,95 vCPU pour chiffrer environ 850 nouvelles connexions TLS par seconde. Il est probable qu'il limite encore le débit mesuré. La capacité réelle du PoC est donc **au moins** de 845 req/s.

## Pistes d'amélioration (production)

1. **TLS** : autoriser le *keep-alive* HTTP et la reprise de session TLS (cache de session, déjà actif par défaut dans HAProxy ; tickets désactivés volontairement). Un vrai navigateur réutilise sa connexion pour toutes les ressources d'une page, ce qui réduit fortement le coût par requête.
2. **Load-balancers** : c'est le prochain goulot côté serveur (1 vCPU chacun, ≈ 0,78 utilisé). Leur donner 2 vCPU (`nbthread`), ou passer en actif/actif avec deux VIP annoncées en DNS round-robin.
3. **Cache** : pour un site statique, un cache HTTP dans HAProxy (`cache`) ou un CDN supprime la charge des backends et absorbe les pics.
4. **Refaire le test depuis plusieurs clients**, pour sortir le générateur de charge de l'équation et trouver la vraie limite du PoC.

Tableau de bord Grafana pendant les essais : `https://monitor.nexicloud.sio/d/nexicloud-overview`, plage 2026-09-27 19:45 à 20:06.
