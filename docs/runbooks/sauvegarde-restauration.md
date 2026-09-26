# Runbook : sauvegarde et restauration

## Vue d'ensemble

Toutes les sauvegardes vont sur un **disque dédié** (`/dev/sdb`, 65 Go, ext4, label `pve-backup`), monté sur `/mnt/pve-backup` et déclaré dans Proxmox comme stockage `backup` avec `is_mountpoint yes` : si le disque n'est pas monté, Proxmox et `nexicloud-backup` refusent d'écrire au lieu de remplir `/`.

Tout est installé par `infra/proxmox/setup_backup.sh` (idempotent, en root sur le host).

| Quoi | Comment | Quand | Rétention | Emplacement |
|---|---|---|---|---|
| Disques des CT critiques : `shop-db-master` (121), `shop-db-slave` (122), `git-01` (131) | job `vzdump` `nexicloud-critical`, mode snapshot, zstd | 01:00 | 7 jours (`keep-daily=7`) | `/mnt/pve-backup/dump/` |
| Disques des autres CT | job `vzdump` `nexicloud-standard`, mode snapshot, zstd | 01:30 | 3 sauvegardes (`keep-last=3`) | `/mnt/pve-backup/dump/` |
| Base de la boutique (`wordpress`) | `mariadb-dump --single-transaction --dump-slave=2 --gtid` **sur l'esclave** | 00:30 | 7 jours | `/mnt/pve-backup/nexicloud/mysql/dumps/` |
| Binlogs du maître | `FLUSH BINARY LOGS` puis copie des binlogs fermés | toutes les 15 min | 8 jours | `/mnt/pve-backup/nexicloud/mysql/binlogs/` |
| Uploads WordPress (bind mount `/srv/nexicloud/shop-uploads`, ignoré par `vzdump`) | archive `tar.zst` | 00:45 | 7 jours | `/mnt/pve-backup/nexicloud/files/` |

Non sauvegardés : `test-01` (100) et `restore-tmp` (149), qui ne contiennent aucune donnée. Le bind mount `/opt/nexicloud` d'`ansible-01` (copie du dépôt) n'est pas sauvegardé non plus : le dépôt est sur GitHub.

**Pourquoi le dump est pris sur l'esclave** : `--single-transaction` ne bloque pas les écritures, mais le dump charge la machine. Sur l'esclave, il ne ralentit pas la boutique. `--dump-slave=2` suspend le thread SQL de réplication le temps du dump (le retard est rattrapé juste après) et écrit dans le dump la position GTID du maître, qui sert de point de départ pour rejouer les binlogs.

**Pourquoi une rétention réduite pour les CT non critiques** : écart à `TASKS.md` (« rétention 7 jours » pour tous les CT). Une sauvegarde complète des 16 CT pèse **7,0 Gio** (mesuré le 2026-09-26 : de 0,3 Go pour un backend Nginx à 1,3 Go pour `monitor-01`, 4 min 20 s au total). Sept jours pour tous demanderaient environ 49 Gio, soit 77 % du disque, sans marge pour la sauvegarde complète exigée avant la reconstruction de la phase 12 ni pour la croissance de Prometheus et de Gitea. Avec la politique retenue, l'occupation prévue est d'environ 26 Gio : 7 × 1,1 Gio pour les CT critiques et 3 × 5,9 Gio pour les autres. Les CT non critiques ne contiennent pas de données propres : ils sont entièrement reconstruits par Ansible (phase 12), la sauvegarde ne sert qu'à accélérer la reprise.

Les services systemd (`nexicloud-backup-db`, `-binlogs`, `-files`) écrivent l'âge de la dernière sauvegarde dans `/var/lib/prometheus/node-exporter/nexicloud_backup.prom`, exposé par le node_exporter du host. Prometheus alerte avec `BackupTooOld` (dump, uploads ou `vzdump` de plus de 26 h) et `BinlogArchiveLate` (binlogs de plus de 45 min). `DiskSpaceLow` couvre le remplissage du disque de sauvegarde.

## RPO et RTO

| Scénario | RPO (perte de données maximale) | RTO (durée de reprise) |
|---|---|---|
| Perte du maître BDD seul | ≈ 0 (réplication, retard < 5 s en temps normal) | ≈ 5 min : promotion de l'esclave (`docs/runbooks/shop.md`) |
| Perte des deux bases, ou erreur logique (table supprimée, commande effacée) | **15 min** : binlogs archivés toutes les 15 min | ≈ 10 min : dump restauré et binlogs rejoués en moins de 30 s pour la base actuelle (`tests/phase-09.sh`, dont 1 min 30 s au total avec la création du CT et l'installation de MariaDB), plus la remise en service de la boutique |
| Perte d'un CT (disque corrompu, mauvaise manipulation) | 24 h (dernier `vzdump`) | ≈ 1 min par CT : 8 s mesurées pour `pct restore` de `shop-db-master`, plus le démarrage. Ou reconstruction par Ansible |
| Perte des uploads | 24 h | quelques minutes (extraction de l'archive) |
| Perte du node entier | **non couvert** : les sauvegardes sont sur la même machine physique | — |

Limites connues du PoC, à traiter en production :
- **Pas de copie hors site** (règle 3-2-1 non respectée) : prévoir Proxmox Backup Server sur une autre machine, avec synchronisation distante.
- **Sauvegardes non chiffrées** sur le disque. Elles sont accessibles à root uniquement (répertoires en `0700`). PBS apporte le chiffrement côté client (RGPD, article 32).
- Les uploads ont un RPO de 24 h : en production, les externaliser dans un stockage objet répliqué.

## Vérifier l'état des sauvegardes

```bash
tests/phase-09.sh                                  # vérifications + test de restauration complet
pvesh get /cluster/backup                          # jobs vzdump
systemctl list-timers 'nexicloud-backup-*'         # prochains dumps
journalctl -u 'nexicloud-backup-*' --since today   # résultats
ls -lh /mnt/pve-backup/dump /mnt/pve-backup/nexicloud/*/*
```

## Restaurer un CT depuis `vzdump`

```bash
ls /mnt/pve-backup/dump/vzdump-lxc-<ctid>-*.tar.zst
pct stop <ctid>
pct restore <ctid> /mnt/pve-backup/dump/vzdump-lxc-<ctid>-<date>.tar.zst --storage local-lvm --force 1
pct start <ctid>
```

`--force 1` écrase le CT existant : c'est une destruction, donc un point d'arrêt ⚠️ (`CLAUDE.md`). Pour restaurer à côté, utiliser un CTID libre (par exemple 149) : le CT restauré garde la même IP, donc il faut la changer (`pct set 149 --net0 ...`) avant de le démarrer.

Pour les frontaux (`shop-web-01/02`), le bind mount des uploads n'est pas dans l'archive : relancer `infra/proxmox/setup_shop_storage.sh` après la restauration.

## Restaurer la base de la boutique (dump + rejeu des binlogs)

C'est ce que fait `tests/phase-09.sh` dans le CT temporaire `restore-tmp` (149).

```bash
# 1. Dernier dump, et position GTID du maître au moment du dump
dump=$(ls -t /mnt/pve-backup/nexicloud/mysql/dumps/wordpress-*.sql.zst | head -n 1)
gtid=$(zstdcat "$dump" | grep -oP "SET GLOBAL gtid_slave_pos='\K[^']+" | tail -n 1)

# 2. Archiver les derniers binlogs du maître, s'il répond encore
systemctl start nexicloud-backup-binlogs.service

# 3. Restaurer le dump sur le serveur cible (<ct>)
zstdcat "$dump" | pct exec <ct> -- mariadb

# 4. Rejouer les binlogs depuis la position du dump (point-in-time recovery).
#    Pour s'arrêter avant une erreur : ajouter --stop-datetime='2026-09-26 14:02:00'
pct exec <ct> -- mkdir -p /root/binlogs
for f in /mnt/pve-backup/nexicloud/mysql/binlogs/mariadb-bin.[0-9]*; do pct push <ct> "$f" /root/binlogs/"$(basename "$f")"; done
pct exec <ct> -- bash -c "mariadb-binlog --start-position='$gtid' --database=wordpress /root/binlogs/mariadb-bin.* | mariadb"
```

Si la cible est `shop-db-master` reconstruit, l'esclave doit ensuite être réinitialisé à partir du maître restauré (nouveau dump, puis `CHANGE MASTER ... MASTER_USE_GTID=slave_pos`), puis `ansible-playbook playbooks/shop.yml --limit shop_db`.

## Restaurer les uploads

```bash
archive=$(ls -t /mnt/pve-backup/nexicloud/files/shop-uploads-*.tar.zst | head -n 1)
zstdcat "$archive" | tar -C /srv/nexicloud -xf -
```

Les fichiers gardent leur propriétaire (UID 100033, c'est-à-dire `www-data` dans les CT non privilégiés).
