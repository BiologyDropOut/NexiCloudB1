# Rapport de tests : Phase 13 (Passbolt)

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 13.1 Serveur Passbolt | 2026-11-29 | ✅ `tests/phase-13.sh` vert (14/14), `changed=0` à la 2ᵉ exécution | Passbolt CE 5.18.0 (image non-root épinglée par digest) avec MariaDB 11.8, sur `passbolt-01` (CTID 103). HTTPS via HAProxy, réservé au réseau maison et au réseau interne. Healthcheck Passbolt : 61 PASS, aucun FAIL |
| 13.2 Comptes | à faire | | |
| 13.3 Import des mots de passe | à faire | | |
| 13.4 Documentation | à faire | | |

## Incidents et corrections (13.1)

| Tentative | Symptôme | Cause | Correction |
|---|---|---|---|
| 1 | `make deploy` : verrou dpkg sur 4 CT | `unattended-upgrades` rattrapait 2 mois de mises à jour (node éteint) | `lock_timeout: 1200` sur les tâches apt du rôle `common` |
| 2 | Erreurs d'E/S. 5 CT passés en lecture seule de secours (`emergency_ro`) : ansible-01, passbolt-01, git-01, monitor-01, dns-01 | **Pool thin `local-lvm` plein à 100 %** : environ 170 Go alloués sur 42 Go, et les blocs supprimés dans les CT n'étaient jamais rendus au pool | `pct fstrim` sur tous les CT : 100 % → 76 %. `fsck` puis redémarrage des 5 CT (inodes orphelins corrigés). Pool étendu de 10 Go avec l'accord de l'utilisateur : 52 Go, environ 62 % (métadonnées LVM sauvegardées dans `backups/`). La réplication MariaDB est restée intacte |
| 3 | Healthcheck Passbolt : 3 FAIL | Empreinte de la clé serveur absente pour `bin/cake` lancé par `docker exec`, dossier JWT modifiable, SSL non forcé | `passbolt.sh cake` passe l'empreinte, clés JWT en lecture seule (`root:www-data`, 0550/0440), `PASSBOLT_SSL_FORCE`. Les sondes HAProxy et Docker envoient `X-Forwarded-Proto: https`, et 127.0.0.1 fait partie des proxys de confiance. La clé serveur a été régénérée avec l'identité `passbolt@nexicloud.sio` (base vide, 0 utilisateur) |

**Point d'amélioration** : le pool thin reste sur-provisionné. Il faudrait un `fstrim` périodique et une alerte sur le taux de remplissage du pool (non retenus pour l'instant).

## Sortie de `tests/phase-13.sh`

```

== 13.1 Serveur Passbolt ==
[PASS] CT 103 (passbolt-01) running
[PASS] stack healthy: db=healthy passbolt=healthy 
[PASS] Passbolt healthcheck: 61 PASS, no FAIL (8 WARN)
[PASS] image pinned by digest
[PASS] https://passbolt.nexicloud.sio/healthcheck/status.json: success (from test-01, TLS verified)
[PASS] login page through the host port 443 (home LAN path): 200
[PASS] refused from other networks (Tailscale: 403)
[PASS] HTTP -> 301 HTTPS
[PASS] HSTS header
[PASS] port 8080 filtered for test-01
[PASS] port 8080 reachable from corp-lb-01
[PASS] passbolt-01 in the vzdump job of the critical CTs
[PASS] daily backup timer active
[PASS] blackbox probe of Passbolt UP in Prometheus

All checks passed
```
