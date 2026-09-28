# Runbook : boutique WooCommerce (LEMP + MariaDB maître/esclave)

## Architecture

```
192.168.1.222:80 ─► VIP 10.10.10.110 (HAProxy, Host: boutique.nexicloud.sio, cookie SERVERID)
                        │
          shop-web-01 (.123)          shop-web-02 (.124)      Nginx + PHP-FPM 8.4, WordPress 7.1.2, WooCommerce 11.1.2
                        │  wp-content/uploads = /srv/nexicloud/shop-uploads (host, bind mount)
                        ▼
          shop-db-master (.121) ──GTID──► shop-db-slave (.122, read_only)   MariaDB 11.8
```

| Élément | Valeur |
|---|---|
| Rôles Ansible | `mariadb`, `shop_web`, `haproxy` ; playbook `playbooks/shop.yml` (importé par `site.yml`) |
| Versions | Épinglées dans `roles/shop_web/defaults/main.yml`, téléchargements vérifiés (SHA-1, SHA-256, SHA-512). `DISALLOW_FILE_MODS` : **aucune mise à jour ni installation de plugin depuis l'admin WordPress**, tout passe par Ansible pour que les deux frontaux restent identiques |
| Secrets (vault) | `vault_wp_db_password`, `vault_mariadb_repl_password`, `vault_wp_admin_password` (compte `shopadmin`), `vault_wp_salts` (identiques sur les deux frontaux) |
| Admin WordPress | `https://boutique.nexicloud.sio/wp-admin/` |
| Tests | `tests/phase-05.sh` (arrête puis redémarre `shop-web-02`) |

## Points d'attention

- **Snapshots impossibles** sur `shop-web-01/02` à cause du bind mount des uploads (même limite que `ansible-01`). Les frontaux ne contiennent aucune donnée propre : on les reconstruit avec Ansible. Les données sont en base (sauvegardée depuis l'esclave, phase 9) et dans `/srv/nexicloud/shop-uploads` sur le host, à sauvegarder séparément (`vzdump` ignore les bind mounts).
- **PHP n'est pas exécuté** dans `wp-content/uploads` (403), car c'est le seul répertoire où `www-data` peut écrire. `xmlrpc.php` est bloqué.
- **Sessions sticky** : HAProxy pose le cookie `SERVERID`. Si le frontal indiqué par le cookie tombe, le client est servi par l'autre, et les sessions WordPress restent valides grâce aux sels identiques.

## Mettre à jour WordPress ou un plugin

1. Changer la version et l'empreinte dans `roles/shop_web/defaults/main.yml` (`sha256sum` du zip téléchargé sur `downloads.wordpress.org`).
2. Tester sur le staging (phase 7), puis `infra/proxmox/ansible.sh ansible-playbook playbooks/shop.yml --limit shop_web`.
3. Mettre à jour la base : `pct exec 123 -- /usr/local/bin/wp --path=/var/www/boutique --allow-root core update-db`.

## Perte du maître BDD : promotion de l'esclave

**Quand** : `shop-db-master` (121) est perdu ou ne reviendra pas rapidement (CT détruit, disque corrompu, MariaDB irrécupérable). Alertes : `InstanceDown shop-db-master`, `MariaDBReplicationStopped` sur l'esclave, et boutique en erreur 500 (`HttpProbeFailed`).
**RPO** : le retard de réplication au moment de la panne (0 s en temps normal, voir `Seconds_Behind_Master`). **RTO** : environ 5 minutes.

Si le maître est seulement redémarré (coupure du node), **ne pas promouvoir** : il revient seul, et l'esclave reprend la réplication (`relay_log_recovery`). Voir « Diagnostic ».

### 1. Promouvoir l'esclave (`shop-db-slave`, 122)

```bash
# a. L'esclave a-t-il tout appliqué ? (Exec_Master_Log_Pos = Read_Master_Log_Pos, pas d'erreur SQL)
pct exec 122 -- mariadb -e "SHOW REPLICA STATUS\G" | grep -E "Running|Seconds_Behind|Read_Master|Exec_Master|Gtid_IO_Pos|Last_SQL_Error"
# b. Le détacher de l'ancien maître et l'ouvrir en écriture
pct exec 122 -- mariadb -e "STOP REPLICA; RESET REPLICA ALL; SET GLOBAL read_only = OFF;"
```

### 2. Rendre la promotion durable (Ansible et sauvegardes)

1. Dans le dépôt, sur le host :
   - `ansible/group_vars/shop_db.yml` : `mariadb_master: shop-db-slave` ;
   - `ansible/inventory/hosts.yml` : `mariadb_role: master` pour `shop-db-slave`, `mariadb_role: slave` pour `shop-db-master`.

   Puis commiter.
2. Appliquer : `infra/proxmox/ansible.sh ansible-playbook playbooks/shop.yml --limit shop-db-slave,shop_web`. Le `wp-config.php` des deux frontaux pointe alors vers `10.10.10.122`, et `read_only` n'est plus remis sur 122. Le pare-feu autorise déjà 3306 depuis les frontaux sur les deux bases.
3. Sauvegardes (le dump se prend sur l'esclave, les binlogs sur le maître) :
   ```bash
   printf 'DB_PRIMARY_CT=122\nDB_REPLICA_CT=121\n' > /etc/default/nexicloud-backup
   # Les binlogs de 122 portent les mêmes noms que ceux de 121 : mettre l'archive de 121 de côté
   mv /mnt/pve-backup/nexicloud/mysql/binlogs /mnt/pve-backup/nexicloud/mysql/binlogs-121-$(date +%F)
   systemctl start nexicloud-backup-binlogs.service
   ```
   Tant que 121 n'est pas reconstruit, le dump quotidien échoue (pas d'esclave) et l'alerte `BackupTooOld` se déclenche au bout de 26 h : **prendre chaque jour un dump de secours sur le maître**. `--single-transaction` évite tout blocage, et `--master-data=2` y écrit la position GTID, nécessaire pour rejouer les binlogs par-dessus :
   ```bash
   pct exec 122 -- mariadb-dump --single-transaction --gtid --master-data=2 --routines --events --triggers \
     --databases wordpress | zstd -q -o /mnt/pve-backup/nexicloud/mysql/dumps/wordpress-$(date +%Y%m%d-%H%M%S).sql.zst
   ```
4. Vérifier : `https://boutique.nexicloud.sio` répond, et une commande de test passe.

### 3. Reconstruire l'ancien maître comme esclave (`shop-db-master`, 121)

```bash
# a. Si l'ancien maître démarre encore : extraire les transactions qu'il avait et que 122 n'a
#    jamais reçues (perdues par la bascule), pour les examiner avec l'équipe NexiCloud
pct exec 121 -- mariadb -Nse "SELECT @@gtid_binlog_pos"     # à comparer avec celui de 122
# b. Repartir d'un CT propre si besoin : pct restore 121 <dernier vzdump> --force 1 (⚠️ validation humaine),
#    ou make deploy s'il a été détruit (le CT est recréé, puis configuré par site.yml)
# c. Recharger les données du nouveau maître, avec sa position GTID
pct exec 122 -- mariadb-dump --single-transaction --gtid --master-data=2 --routines --events --triggers \
  --databases wordpress > /root/resync.sql
gtid=$(grep -oP "gtid_slave_pos='\K[^']+" /root/resync.sql | tail -n 1)
pct exec 121 -- mariadb -e "STOP REPLICA; RESET MASTER; SET GLOBAL read_only = OFF;"
pct exec 121 -- mariadb < /root/resync.sql
pct exec 121 -- mariadb -e "SET GLOBAL gtid_slave_pos = '$gtid';"
rm /root/resync.sql
# d. Ansible le rebranche en esclave de 122 (CHANGE MASTER en GTID, read_only, démarrage)
infra/proxmox/ansible.sh ansible-playbook playbooks/shop.yml --limit shop_db
pct exec 121 -- mariadb -e "SHOW REPLICA STATUS\G" | grep -E "Running|Seconds_Behind|Master_Host"
```

Ensuite : `tests/phase-05.sh` et `tests/phase-09.sh` (mettre à jour les variables `MASTER` et `SLAVE` en tête des scripts, ou revenir à la situation initiale).

**Revenir à la situation initiale** (121 maître), dans une fenêtre de maintenance : même procédure dans l'autre sens, après avoir vérifié que 121 est à jour (`Seconds_Behind_Master: 0`). Mettre la boutique en maintenance pendant la bascule (`wp maintenance-mode activate`) pour qu'aucune écriture n'arrive sur l'ancien maître.

## Diagnostic

```bash
pct exec 122 -- mariadb -e "SHOW REPLICA STATUS\G" | grep -E "Running|Seconds_Behind|Last_.*Error"
pct exec 123 -- /usr/local/bin/wp --path=/var/www/boutique --allow-root core is-installed && echo OK
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: boutique.nexicloud.sio' http://10.10.10.123/health.php
pct exec 123 -- tail -20 /var/log/nginx/error.log
```
