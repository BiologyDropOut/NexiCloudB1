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

Le RPO dépend du retard de réplication au moment de la panne (en temps normal 0 s, voir `Seconds_Behind_Master`).

```bash
# 1. Vérifier que l'esclave a tout appliqué, puis l'arrêter comme esclave
pct exec 122 -- mariadb -e "SHOW REPLICA STATUS\G" | grep -E "Running|Seconds_Behind|Gtid_IO_Pos"
pct exec 122 -- mariadb -e "STOP REPLICA; RESET REPLICA ALL; SET GLOBAL read_only=OFF;"
# 2. Rendre la promotion persistante dans Ansible (sinon read_only revient) :
#    group_vars/shop_db.yml       : mariadb_master: shop-db-slave
#    inventory/hosts.yml          : mariadb_role master sur shop-db-slave, slave sur shop-db-master
#    puis commit et :
infra/proxmox/ansible.sh ansible-playbook playbooks/shop.yml
#    (wp-config.php des frontaux pointe alors vers 10.10.10.122)
# 3. L'ancien maître réparé redevient esclave : le reconstruire depuis un dump de
#    la nouvelle base, puis relancer shop.yml.
```

Le runbook complet (tâche 11.4) détaillera la resynchronisation de l'ancien maître.

## Diagnostic

```bash
pct exec 122 -- mariadb -e "SHOW REPLICA STATUS\G" | grep -E "Running|Seconds_Behind|Last_.*Error"
pct exec 123 -- /usr/local/bin/wp --path=/var/www/boutique --allow-root core is-installed && echo OK
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: boutique.nexicloud.sio' http://10.10.10.123/health.php
pct exec 123 -- tail -20 /var/log/nginx/error.log
```
