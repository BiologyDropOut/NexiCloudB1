# Plan d'adressage

## Réseaux

| Réseau | Bridge | Adresse du host | Rôle |
|---|---|---|---|
| `192.168.1.0/24` | `vmbr0` (sur `nic0`) | `192.168.1.222` (gw `192.168.1.1`) | WAN / LAN de l'école : seul réseau exposé |
| **`10.10.10.0/24`** | **`vmbr1`** (sans port physique) | **`10.10.10.1`** | Réseau interne du PoC : tous les CT |
| `172.16.0.0/16` | `vmbr2` | `172.16.1.1` | Existant, hors PoC, non modifié |

**Paramètres communs à tous les CT :**
- interface `eth0` sur `vmbr1`, en IP statique `/24` ;
- passerelle `10.10.10.1` : le host, avec MASQUERADE vers `vmbr0` via `infra/proxmox/nat/nft-portfw.sh` ;
- DNS `10.10.10.101` (`dns-01`) dès la phase 2, et `1.1.1.1` avant ;
- domaine de recherche `nexicloud.sio`.

**Règle de nommage** : l'IP suit le CTID, donc CTID `N` → `10.10.10.N`. Les adresses `.2` à `.99` ne sont pas utilisées et restent libres pour des besoins ponctuels.

## Conteneurs

La RAM et le disque viennent du budget de `docs/00-audit.md`. Tous les CT sont en Debian 13, non privilégiés, et membres du pool `nexicloud`.

| CTID | Hostname | IP | Rôle | RAM | Disque | Phase |
|---|---|---|---|---|---|---|
| 100 | `test-01` | 10.10.10.100 | CT de test : ping, `dig`, `curl`, `siege` | 512 Mo | 8 Go | 1.4 |
| 101 | `dns-01` | 10.10.10.101 | Unbound, zone locale `nexicloud.sio` | 256 Mo | 4 Go | 2 |
| 102 | `ansible-01` | 10.10.10.102 | Contrôleur Ansible | 1024 Mo | 8 Go | 3 |
| 103 | `passbolt-01` | 10.10.10.103 | Passbolt CE + MariaDB (Docker, port 8080 via HAProxy uniquement) | 1536 Mo | 8 Go | 13.1 |
| — | *VIP* `corp-vip` | **10.10.10.110** | IP virtuelle VRRP (Keepalived), portée par `corp-lb-01` ou `corp-lb-02`. Ce n'est pas un CT | — | — | 4.2 |
| 111 | `corp-web-01` | 10.10.10.111 | Backend Nginx du site Corporate | 256 Mo | 4 Go | 4.1 |
| 112 | `corp-web-02` | 10.10.10.112 | Backend Nginx du site Corporate | 256 Mo | 4 Go | 4.1 |
| 113 | `corp-web-03` | 10.10.10.113 | Backend Nginx du site Corporate | 256 Mo | 4 Go | 4.1 |
| 114 | `corp-web-04` | 10.10.10.114 | Backend ajouté par le scale-out | 256 Mo | 4 Go | 4.3 |
| 115 | `corp-lb-01` | 10.10.10.115 | HAProxy + Keepalived (MASTER, priorité 150) | 256 Mo | 4 Go | 4.2 |
| 116 | `corp-lb-02` | 10.10.10.116 | HAProxy + Keepalived (BACKUP, priorité 100) | 256 Mo | 4 Go | 4.2 |
| 121 | `shop-db-master` | 10.10.10.121 | MariaDB maître (binlogs, GTID) | 768 Mo | 8 Go | 5.1 |
| 122 | `shop-db-slave` | 10.10.10.122 | MariaDB esclave (`read_only=ON`), source des `mysqldump` | 768 Mo | 8 Go | 5.1 |
| 123 | `shop-web-01` | 10.10.10.123 | Nginx + PHP-FPM, WordPress/WooCommerce | 768 Mo | 8 Go | 5.2 |
| 124 | `shop-web-02` | 10.10.10.124 | Nginx + PHP-FPM, WordPress/WooCommerce | 768 Mo | 8 Go | 5.2 |
| 131 | `git-01` | 10.10.10.131 | Gitea (web 3000, SSH 22) | 512 Mo | 8 Go | 6 |
| 132 | `ci-01` | 10.10.10.132 | Runner CI (Gitea Actions `act_runner`) | 1024 Mo | 10 Go | 7.2 |
| 133 | `staging-01` | 10.10.10.133 | Docker + compose (`nesting=1,keyctl=1`) | 2048 Mo | 16 Go | 7.1 |
| 141 | `monitor-01` | 10.10.10.141 | Prometheus, Grafana (3000), Alertmanager | 1536 Mo | 16 Go | 8 |
| 142 | `stress-01` | 10.10.10.142 | Banc de stress : console (8000), Traefik (métriques 8082), workers Docker autoscalés | 1536 Mo | 8 Go | 14.1 |
| 149 | `restore-tmp` | 10.10.10.149 | CT temporaire du test de restauration, détruit après usage | 512 Mo | 8 Go | 9.2 |

Les plages de CTID suivent `CLAUDE.md` : 100-109 infra, 110-119 Corporate, 120-129 Boutique, 130-139 Dev, 140-149 supervision et sauvegardes.

## Noms DNS (zone `nexicloud.sio`, servie par `dns-01`)

| Nom | Cible | Commentaire |
|---|---|---|
| `www` | 10.10.10.110 (VIP) | Site Corporate, via HAProxy |
| `boutique` | 10.10.10.110 (VIP) | HAProxy route selon l'en-tête `Host` vers `shop-web-01/02` (sessions sticky) |
| `staging` | 10.10.10.110 (VIP) | Pile Docker de staging via HAProxy, réservée au réseau maison et au réseau interne (403 sinon) |
| `git` | 10.10.10.110 (VIP) | Gitea via HAProxy : web par l'en-tête `Host`, SSH Git sur le port 31913 (TCP) |
| `ci` | 10.10.10.132 | Runner CI |
| `monitor` | 10.10.10.110 (VIP) | Grafana via HAProxy, réservé au réseau maison et au réseau interne (403 sinon) |
| `passbolt` | 10.10.10.110 (VIP) | Passbolt via HAProxy, réservé au réseau maison et au réseau interne (403 sinon) |
| `stress` | 10.10.10.110 (VIP) | Console du banc de stress via HAProxy, réservée au réseau maison et au réseau interne (403 sinon) |
| `infra` | 10.10.10.110 (VIP) | Schéma de l'infrastructure, servi par HAProxy, réservé au réseau maison et au réseau interne, avec mot de passe (phase 15) |
| `<hostname>` | IP du CT | Un enregistrement A par CT du tableau ci-dessus, plus `corp-vip` |

## Ports exposés sur le host (`192.168.1.222`)

Toutes les redirections passent par `infra/proxmox/nat/nft-portfw.sh`, qui crée des règles DNAT dans la table dédiée `ip portfw`. Chaque ajout de redirection est un point d'arrêt ⚠️ (`CLAUDE.md`).
- Les ports **80 et 443** sont fixés manuellement : le host ne les utilise pas.
- Les autres ports sont **calculés par le script** (hash de l'IP et du port, plage 10000-32767). Les valeurs ci-dessous sont celles que le script produit (vérifié en bac à sable avec `nft-portfw.sh check`).

| Port hôte | Destination | Service | Mise en place |
|---|---|---|---|
| 80/tcp | 10.10.10.110:80 | Redirection 301 vers HTTPS (depuis la phase 10) | 4.2 ⚠️ validé |
| 443/tcp | 10.10.10.110:443 | HTTPS de tous les sites (terminaison TLS sur HAProxy) | 10.1 ⚠️ validé (2026-09-27) |
| 53/udp et 53/tcp | 10.10.10.101:53 | DNS pour le réseau maison `192.168.1.0/24` (vue « maison » d'Unbound, écart validé au critère 2.1, voir `docs/runbooks/dns.md`) | 2.1 bis ⚠️ validé |
| 24132/tcp | 10.10.10.100:22 | SSH vers le CT de test (preuve de redirection, test 1.4) | 1.4 ⚠️ validé |
| 12256/tcp | 10.10.10.110:8404 | Page de stats HAProxy (suit la VIP), en HTTPS et protégée par mot de passe | 4.2 ⚠️ validé |
| 31913/tcp | 10.10.10.110:31913 → `git-01:2222` | Gitea, clone et push en SSH (HAProxy TCP, puis serveur SSH intégré de Gitea). URL identique partout : `ssh://git@git.nexicloud.sio:31913/…` | 6.1 ⚠️ validé |
| ~~12123/tcp~~ | — | **Non ouvert** : l'interface web de Gitea passe par le port 80 (HAProxy, `Host: git.nexicloud.sio`) | 6.1 |
| ~~32473/tcp~~ | — | **Non ouvert** : le staging passe par le port 80 (HAProxy, `Host: staging.nexicloud.sio`), réservé au réseau maison et au réseau interne (décision validée) | 7.1 |
| ~~14633/tcp~~ | — | **Non ouvert** : Grafana passe par le port 80 (HAProxy, `Host: monitor.nexicloud.sio`), réservé au réseau maison et au réseau interne (décision validée) | 8.1 |

**Ports non exposés** (accessibles uniquement depuis `10.10.10.0/24`) : MariaDB 3306, PHP-FPM, exporters Prometheus, Prometheus 9090 et Alertmanager 9093. Les backends Nginx ne sont joignables que via HAProxy.

**Ports déjà utilisés par le host**, à ne jamais rediriger (le script les refuse) : 22 (SSH), 111 (rpcbind), 3128 (spiceproxy), 8006 (interface Proxmox), ainsi que 25 et 85, qui n'écoutent qu'en local.
