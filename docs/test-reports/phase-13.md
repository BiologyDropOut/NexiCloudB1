# Rapport de tests : Phase 13 (Passbolt)

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 13.1 Serveur Passbolt | 2026-11-29 | ✅ `tests/phase-13.sh` vert (14/14), `changed=0` à la 2ᵉ exécution | Passbolt CE 5.18.0 (image non-root épinglée par digest) avec MariaDB 11.8, sur `passbolt-01` (CTID 103). HTTPS via HAProxy, réservé au réseau maison et au réseau interne. Healthcheck Passbolt : 61 PASS, aucun FAIL |
| 13.2 Comptes | 2026-11-29 | ✅ section 13.2 verte, `passbolt_accounts.yml` à `changed=0` | Compte technique `ansible@nexicloud.sio` (rôle `user`, clé RSA 3072 avec sous-clé de chiffrement, générée sur ansible-01), connexion `go-passbolt-cli` 0.5.3. L'administrateur s'est inscrit dans le navigateur. Son compte a été recréé une fois, après une phrase de passe mal tapée à l'inscription (procédure dans le runbook) |
| 13.3 Import des mots de passe | 2026-11-29 | ✅ section 13.3 verte, `passbolt_sync.yml` à `changed=0` | 20 secrets (19 variables du vault + mot de passe du vault) dans « NexiCloud PoC », sans doublon, valeur déchiffrée identique au vault, partagés avec l'administrateur en propriétaire |
| 13.4 Documentation et non-régression | 2026-11-30 | ✅ `tests/run_all.sh` entièrement vert (phases 0 à 14, 461 contrôles) | Runbook `docs/runbooks/passbolt.md`, README, architecture, RGPD, audit (I6) |

## Incidents et corrections (13.1)

| Tentative | Symptôme | Cause | Correction |
|---|---|---|---|
| 1 | `make deploy` : verrou dpkg sur 4 CT | `unattended-upgrades` rattrapait 2 mois de mises à jour (node éteint) | `lock_timeout: 1200` sur les tâches apt du rôle `common` |
| 2 | Erreurs d'E/S. 5 CT passés en lecture seule de secours (`emergency_ro`) : ansible-01, passbolt-01, git-01, monitor-01, dns-01 | **Pool thin `local-lvm` plein à 100 %** : environ 170 Go alloués sur 42 Go, et les blocs supprimés dans les CT n'étaient jamais rendus au pool | `pct fstrim` sur tous les CT : 100 % → 76 %. `fsck` puis redémarrage des 5 CT (inodes orphelins corrigés). Pool étendu de 10 Go avec l'accord de l'utilisateur : 52 Go, environ 62 % (métadonnées LVM sauvegardées dans `backups/`). La réplication MariaDB est restée intacte |
| 3 | Healthcheck Passbolt : 3 FAIL | Empreinte de la clé serveur absente pour `bin/cake` lancé par `docker exec`, dossier JWT modifiable, SSL non forcé | `passbolt.sh cake` passe l'empreinte, clés JWT en lecture seule (`root:www-data`, 0550/0440), `PASSBOLT_SSL_FORCE`. Les sondes HAProxy et Docker envoient `X-Forwarded-Proto: https`, et 127.0.0.1 fait partie des proxys de confiance. La clé serveur a été régénérée avec l'identité `passbolt@nexicloud.sio` (base vide, 0 utilisateur) |

**Point d'amélioration** : le pool thin reste sur-provisionné. Il faudrait un `fstrim` périodique et une alerte sur le taux de remplissage du pool (non retenus pour l'instant).


## Mise au point (13.2 et 13.3)

| Symptôme | Cause | Correction |
|---|---|---|
| API : « The OpenPGP key can not be used to encrypt » | `--quick-gen-key ... default` ne crée pas de sous-clé de chiffrement | `sign,cert` puis `--quick-add-key ... encr` |
| Import en échec pour certaines valeurs | une valeur qui commence par `-` (clé PEM) est lue comme une option | valeurs passées en `--option=valeur` |
| Liste des secrets vue comme une chaîne | ansible-core 2.19 : un bloc `{% %}` produit du texte | sérialisation `to_json`, puis `from_json` |
| Partage en échec | la tâche déléguée à passbolt-01 héritait de `connection: local` | `ansible_connection: ssh` sur la tâche |
| Test : 40 secrets au lieu de 20 | `folders_relations` contient une ligne par utilisateur et par élément | comptage `DISTINCT` |

## Non-régression (2026-11-30)

Pour la phase 10, l'exclusion de `/var/lib/docker` du contrôle des fichiers en écriture à tous a été validée par le client : l'image Passbolt amont livre 12 fichiers en 0666 (audit I6). Pour la phase 3, le clone Git du code boutique sur ansible-01 était corrompu, séquelle de l'incident disque. Les dépôts Gitea ont été vérifiés (`fsck` propre) et le clone a été reconstruit. Passage final de `tests/run_all.sh` : toutes les phases vertes.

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

== 13.2 Comptes ==
[PASS] account active with its role: ansible@nexicloud.sio 1 user
[PASS] account active with its role: paulrousseliere@orange.fr 1 admin
[PASS] technical account key on ansible-01 only (0600, not on passbolt-01)
[PASS] go-passbolt-cli logs in as ansible@nexicloud.sio
[PASS] passbolt_accounts.yml idempotent (changed=0)

== 13.3 Import de tous les mots de passe ==
[PASS] passbolt_sync.yml idempotent (changed=0)
[PASS] folder « NexiCloud PoC »: 20 secrets (19 vault variables + vault password), no duplicate
[PASS] decrypted « Grafana (admin) » = vault_grafana_admin_password
[PASS] all 20 secrets shared with the administrator (owner)

All checks passed
```
