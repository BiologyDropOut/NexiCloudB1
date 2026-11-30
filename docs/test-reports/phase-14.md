# Rapport de tests : Phase 14 (banc de stress et autoscaling Docker)

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 14.1 Plateforme du banc | 2026-11-29 | ✅ `tests/phase-14.sh` section 14.1 verte, `changed=0` à la 2ᵉ exécution, `ansible-lint` propre | `stress-01` (CTID 142) créé par `make deploy` (`cts.list`). Traefik v3.7.20 épinglé, console derrière HAProxy (LAN + interne, Basic auth), pare-feu sur le hook forward, job Prometheus `traefik_stress` (5 s), sonde blackbox, vzdump standard |
| 14.2 Autoscaling | 2026-11-29 | ✅ | Au repos 1 worker, sous 45 req/s 5 workers, après la charge retour à 1 (drain puis suppression), aucun conteneur orphelin |
| 14.3 Page temps réel | 2026-11-29 | ✅ | Flux SSE complet à travers HAProxy. JavaScript vérifié avec `node --check` |
| 14.4 Documentation et non-régression | 2026-11-30 | ✅ `tests/run_all.sh` entièrement vert (phases 0 à 14, 461 contrôles) | Runbook `docs/runbooks/banc-de-stress.md`, README, plan d'adressage, architecture, RGPD |

## Mise au point (14.2)

| Tentative | Symptôme | Cause | Correction |
|---|---|---|---|
| 1 | Build de l'image console en échec | Option `--require-virtualenv=false` invalide pour pip | `--root-user-action=ignore` |
| 2 | Pas de montée en charge : 1 seul worker, 515 réponses 404 sur 675 | Le worker saturé ratait son healthcheck, sortait de Traefik (404), et le débit *servi* mesuré s'effondrait (≈ 9 req/s) | Autoscaler basé sur la **demande** (`traefik_entrypoint_requests_total`), délestage 503 dans le worker, healthcheck tolérant (3 échecs) |
| 3 | Test vert, mais à 120 req/s, workers « malades » en cascade, ≈ 30 req/s réussies, p95 ≥ 5 s | Le healthcheck lançait un interpréteur Python (≈ 30 ms de CPU) dans le même quota de 0,25 CPU, avec une file de 16 requêtes par worker | Healthcheck `sh` sur un battement de cœur dans `/dev/shm`, file ramenée à 4, cible par défaut de 8 req/s par réplica (≈ 65 % de la capacité) |

Démonstration après correction (rampe de 60 req/s sur 150 s, 20 ms de CPU, cible de 8, max 8) :

| t (s) | cible | reçu | 2xx | p95 (ms) | réplicas prêts | CPU CT |
|---|---|---|---|---|---|---|
| 20 | 11 | 4 | 4 | 49 | 1 | 37 % |
| 40 | 23 | 16 | 13 | 490 | 3 | 31 % |
| 60 | 34 | 27 | 26 | 247 | 4 | 36 % |
| 80 | 46 | 39 | 39 | 227 | 5 | 47 % |
| 100 | 57 | 50 | 50 | 221 | 7 | 55 % |
| 120 | 60 | 59 | 59 | 203 | 8 | 60 % |
| 140 | 60 | 59 | 59 | 196 | 8 | 65 % |

Le débit « reçu » a 10 à 20 s de retard sur la cible, à cause du scrape de 5 s et de la fenêtre `rate` de 20 s.


## Évolutions du 2026-11-30

| Demande ou constat | Changement | Validation |
|---|---|---|
| 150 req/s par worker | Mesures sur un worker seul : capacité ≈ CPU / (CPU par requête + 1,5 ms). Passage à 0,5 CPU, 2 ms par requête, CT à 4 vCPU | palier de 750 req/s, 5 workers à 150 req/s, 99,4 % de 2xx |
| « À 500 req/s, tout casse » (client) | Réglage du client à 10 ms par requête, donc au-delà de la capacité. Surtout, Traefik n'avait **aucun délai** vers les workers : 3 119 sockets CLOSE-WAIT, et Traefik restait à 150 % de CPU après le test. Ajout de délais (dial 2 s, réponse 5 s), d'un plafond CPU pour Traefik et la console, et d'une capacité estimée avec avertissement sur la page | même scénario rejoué : environ 266 req/s réussies (la capacité), puis 0 CLOSE-WAIT et Traefik à 2,5 % de CPU. Nouveau contrôle dans 14.2 |
| 12 workers au plus | 0,25 CPU par worker (≈ 90 req/s), 12 au plus, cible de 60 req/s par réplica | rampe jusqu'à 700 req/s : 1 à 12 réplicas, 100 % de 2xx en fin de rampe |
| Au repos, 2 workers après un redémarrage | Sans série Prometheus, l'autoscaler gardait les réplicas en trop | demande considérée nulle quand Prometheus répond sans série |

## Sortie de `tests/phase-14.sh`

```

== 14.1 Plateforme du banc ==
[PASS] CT 142 (stress-01) running
[PASS] stack healthy: console=healthy traefik=healthy 
[PASS] Traefik image pinned by digest
[PASS] https://stress.nexicloud.sio/healthz ok, Prometheus reachable (from test-01, TLS verified)
[PASS] page without password: 401
[PASS] page with the password: 200
[PASS] through the host port 443 (home LAN path): 200
[PASS] refused from other networks (Tailscale: 403)
[PASS] form POST refused (CSRF guard): 415
[PASS] port 8000 filtered for test-01
[PASS] port 8082 filtered for test-01
[PASS] console port reachable from corp-lb-01
[PASS] Prometheus scrapes Traefik (job traefik_stress up)
[PASS] blackbox probe of the console UP
[PASS] stress-01 in the vzdump job of the standard CTs

== 14.2 Autoscaling piloté par Prometheus ==
[PASS] at rest: 1 worker (the minimum)
[PASS] under load (45 req/s): scaled up to 5 workers (Prometheus: 44 req/s)
[PASS] requests served by 5 ready workers (502 OK)
[PASS] after the load: back to 1 worker (drained then removed)
[PASS] no stopped worker left behind (AutoRemove)
[PASS] scale up and scale down events logged (4)
[PASS] after an overload (200 req/s for ~40 req/s of capacity): Traefik healthy, 0 CLOSE-WAIT socket(s)

== 14.3 Page temps réel ==
[PASS] SSE stream through HAProxy: full state every second
[PASS] runbook docs/runbooks/banc-de-stress.md

All checks passed
```
