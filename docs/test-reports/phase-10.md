# Rapport de tests : Phase 10

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 10.1 HTTPS | 2026-09-27 | ✅ 23/23 PASS (1ʳᵉ tentative du test) | CA interne ECDSA P-384 avec contraintes de nom (`infra/proxmox/create_ca.sh`, clé dans le vault), certificats émis par Ansible pour les deux load-balancers. **`curl --cacert ca.pem https://www.nexicloud.sio` → 200, HTTP → 301**, via le port 443 du host (ouverture validée le 2026-09-27). Les 5 sites en HTTPS depuis `test-01` (certificat vérifié grâce à la CA installée sur tous les CT). HSTS et en-têtes de sécurité, `Server` masqué, TLS 1.0/1.1 refusés, TLS 1.2/1.3 acceptés, HTTP/2. Stats HAProxy en HTTPS. Plus aucun lien `http://` dans la boutique. `site.yml` : `changed=0` à la 2ᵉ exécution. **Non-régression** des phases 4 à 8, adaptées à HTTPS : toutes vertes, y compris le pipeline CI (clone et smoke test en HTTPS) |
| 10.2 Anti-DDoS | 2026-09-27 | ✅ 11/11 PASS (1ʳᵉ tentative du test) | Limitation HAProxy (stick-table, 429 au-delà de 500 req/10 s par IP, `timeout http-request` contre Slowloris) et fail2ban sur les deux load-balancers (journal HAProxy, ban nftables de 10 min). **`siege -c 200 -t 30S` depuis `test-01`** : 494 requêtes servies, puis des 429, puis **ban de `10.10.10.100`** (1 036 réponses 429 comptées, IP visible dans `fail2ban-client status` et dans le set nftables). L'attaquant banni n'obtient plus aucune réponse, et **le client légitime (le host) obtient 90/90 HTTP 200 pendant l'attaque**. Débannissement, puis `test-01` retrouve un 200. `corporate.yml` et `test_client.yml` : `changed=0` à la 2ᵉ exécution |
| 10.3 Montée en charge | 2026-09-27 | ✅ rapport `docs/test-reports/charge.md` | `siege` progressif (50, 100, 200 utilisateurs, 60 s) sur la VIP en HTTPS, avant (3 backends) et après (4 backends) le scale-out, avec `test-01` exempté à chaud de la limitation et de fail2ban, puis rétabli. **≈ 845 req/s, 0 % d'erreurs sur 304 000 requêtes, p95 100 / 200 / 610-640 ms.** Aucun gain avec le 4ᵉ backend : les backends sont quasi inactifs (0,18 vCPU), et le coût est dans le TLS (client et load-balancer actif). Soit 6 fois le besoin estimé en pointe |
| 10.4 Audit de sécurité | 2026-09-27 | ✅ 14/14 PASS (1ʳᵉ tentative du test), rapport `docs/audit-securite.md` | `nmap` externe (TCP complet et UDP) et interne (TCP complet, 18 hôtes), `lynis` et recherche des fichiers en écriture à tous sur les 17 CT (`playbooks/audit.yml`). **2 critiques, corrigés** : supervision (API Alertmanager et Prometheus, Grafana en direct) et MariaDB joignables depuis tous les CT. Corrigés par le nouveau rôle `firewall` (nftables, table dédiée) sur `monitor-01`, les bases et `git-01`, et par la fermeture du port de cluster d'Alertmanager. 3 avertissements corrigés (redirections SSH, bannière Postfix, Gitea en direct), 8 planifiés, dont `rpcbind` exposé par le host (validation requise). Audit relancé : indice lynis 66–68 → **69–71**, 0 port sensible joignable depuis `test-01`. `site.yml` : `changed=0` à la 2ᵉ exécution |

## Incidents pendant la tâche 10.1

- `create_ca.sh`, 1ʳᵉ exécution : `ansible-vault` refuse les descripteurs non bloquants de l'environnement de l'agent. Le script s'est arrêté avant toute écriture (vault intact, vérifié). Corrections : redirection des entrées et sorties d'`ansible-vault`, et distinction explicite entre « vault illisible » et « clé absente », qui étaient confondus.
- `ansible-vault encrypt --output` réécrivait le vault en `0600` : le contrôleur (`nexiadmin`) ne pouvait plus le lire. Le mode `0644` a été rétabli (le fichier est chiffré), et le script installe désormais le fichier chiffré avec ce mode.
- Idempotence : la génération du CSR (en mémoire) était toujours marquée `changed`. Elle est maintenant déclarée sans changement, et le certificat n'est réémis que si le CSR diffère ou si l'expiration approche.
- Le fichier `.runner` du runner CI gardait l'URL `http://` de l'enregistrement. Or l'API en POST ne suit pas une redirection 301 : l'adresse y est maintenant tenue à jour par Ansible.

## Incidents pendant la tâche 10.2

- Essai manuel avant l'écriture du test : HAProxy renvoyait bien les 429 (14 427 lignes), mais fail2ban n'en comptait aucune. Avec le backend `systemd`, fail2ban préfixe chaque ligne par `<hôte> haproxy[<pid>]:`, alors que le filtre était ancré sur l'IP en début de ligne. Corrigé avec `%(__prefix_line)s` (inclusion de `common.conf`), puis vérifié avec `fail2ban-regex` sur un export du journal : 1 934 lignes reconnues sur 2 000, contre 0 avant.

## Incidents pendant la tâche 10.3

- **Coupure du node** (redémarrage vers 19:40) juste après le lancement d'un premier `charge.sh`. Il n'y a eu aucune incidence : les réglages à chaud (exemption de `test-01`, maintenance de `corp-web-04`) étaient en mémoire et ont disparu avec le redémarrage. Seul un `results.csv` vide restait, et il a été supprimé. J'ai vérifié les 17 CT, les serveurs HAProxy, les 5 sites en HTTPS, la réplication et le disque de sauvegarde.
- 1ᵉʳ essai à blanc : aucune ligne de `siege` lue, à cause des codes couleur ANSI dans son journal. Ils sont retirés avant l'analyse.
- 1ʳᵉ série complète : le client `test-01` (1 vCPU) saturait, ce qui la rendait non représentative (voir le rapport). Le script donne maintenant 4 vCPU au client pendant le test, puis rétablit sa configuration.
- Pour exempter `test-01` à chaud sans toucher à la configuration, la liste des IP exemptées de la limitation est passée dans un fichier ACL (`/etc/haproxy/trusted_src.acl`, géré par Ansible), et `socat` a été ajouté au rôle `haproxy`.

## Incidents pendant la tâche 10.4

- `playbooks/audit.yml`, 1ʳᵉ exécution : `find` renvoie le code 1 dans les CT non privilégiés (montages lxcfs illisibles), même quand la recherche est complète. Le code de retour est maintenant ignoré, et le tube `| sort` est remplacé par `sort -o` (règle ansible-lint `risky-shell-pipe`).
- Idempotence du rôle `firewall` : sur les bases, la liste des sources MariaDB changeait d'ordre à chaque exécution (le filtre `difference` ne conserve pas l'ordre). Remplacé par `reject`.

## Incident de non-régression (2026-09-28) : coupure brutale du node

La non-régression de fin de phase a échoué sur les phases 5, 8 et 9 après une coupure brutale du node pendant la nuit (redémarrage à 09:10) :
- **Réplication arrêtée** (phases 5 et 8) : le *relay log* de l'esclave, pas encore écrit sur disque, était tronqué (« Event invalid »), et MariaDB n'a pas relancé la réplication. Réparée avec `STOP SLAVE; RESET SLAVE; START SLAVE` : avec GTID, la position appliquée est dans une table InnoDB résistante aux crashs, et le relay log est simplement téléchargé à nouveau. Rattrapage de 159 transactions, et sommes de contrôle identiques sur le maître et l'esclave pour `wp_posts`, `wp_postmeta`, `wp_options` et `wp_users`. **Aucune perte de données.** Prévention (rôle `mariadb`) : `relay_log_recovery = ON` sur l'esclave (il jette et retélécharge son relay log après un crash), et `sync_binlog = 1` sur les deux bases (aucune transaction validée absente du binlog après une coupure).
- **Sauvegardes de la nuit manquées** (phase 9) : les jobs `vzdump` de 01:00 et 01:30 n'ont pas tourné, parce que le node était éteint. Le test l'a détecté à raison (archives de plus de 26 h), comme l'aurait fait l'alerte `BackupTooOld`. Prévention (`setup_backup.sh`) : option `repeat-missed`, pour qu'un job manqué tourne au démarrage suivant. Une sauvegarde complète a été relancée à la main (16 CT).

## Non-régression de fin de phase

`tests/run_all.sh` le 2026-09-28 : **phases 0 à 10 vertes**, après les corrections de résistance aux coupures (réplication, `repeat-missed`). À la demande du client, le résolveur DNS récursif exposé au réseau maison est conservé : il figure comme point d'amélioration A12 dans `docs/audit-securite.md`. `rpcbind` (A4) reste en attente de validation.
