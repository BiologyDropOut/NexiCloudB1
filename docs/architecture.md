# Architecture du PoC NexiCloud (tâche 11.2)

Un node Proxmox VE 9 unique (VM VirtualBox, 8 vCPU, 9,7 Gio de RAM) héberge 17 conteneurs LXC Debian 13 non privilégiés sur un réseau interne isolé. Le détail des adresses est dans [`ip-plan.md`](ip-plan.md). Une version modifiable est dans [`architecture.drawio`](architecture.drawio), à ouvrir avec [diagrams.net](https://app.diagrams.net).

## 1. Réseau et conteneurs

```mermaid
flowchart TB
    subgraph LAN["Réseau maison 192.168.1.0/24"]
        client["Poste client<br/>navigateur, git"]
    end

    subgraph NODE["Node Proxmox pve (192.168.1.222)"]
        direction TB
        nat["nftables table ip portfw<br/>DNAT 80, 443, 53, 12256, 31913, 24132<br/>MASQUERADE sortant"]
        hostsvc["Services du host<br/>chrony, node_exporter (10.10.10.1:9100)<br/>vzdump + nexicloud-backup<br/>disque /dev/sdb → /mnt/pve-backup"]

        subgraph VMBR1["vmbr1 : réseau interne 10.10.10.0/24 (sans port physique)"]
            direction TB
            subgraph INFRA["Infrastructure (100-109)"]
                dns["dns-01 .101<br/>Unbound, zone nexicloud.sio"]
                ans["ansible-01 .102<br/>contrôleur Ansible, passerelle CI → prod"]
                test["test-01 .100<br/>siege, nmap"]
                pb["passbolt-01 .103<br/>Passbolt CE + MariaDB (Docker)<br/>coffre des mots de passe"]
            end
            subgraph CORP["Corporate (110-119)"]
                vip(("VIP .110<br/>VRRP"))
                lb1["corp-lb-01 .115<br/>HAProxy + Keepalived MASTER<br/>TLS, limitation, fail2ban"]
                lb2["corp-lb-02 .116<br/>HAProxy + Keepalived BACKUP"]
                web["corp-web-01..04 .111-.114<br/>Nginx statique"]
            end
            subgraph SHOP["Boutique (120-129)"]
                sweb["shop-web-01/02 .123-.124<br/>Nginx + PHP-FPM, WooCommerce"]
                dbm[("shop-db-master .121<br/>MariaDB, binlogs GTID")]
                dbs[("shop-db-slave .122<br/>read_only, source des dumps")]
            end
            subgraph DEV["Dev (130-139)"]
                git["git-01 .131<br/>Gitea"]
                ci["ci-01 .132<br/>act_runner (mode host)"]
                stg["staging-01 .133<br/>Docker compose : nginx, php, mariadb"]
            end
            subgraph MON["Supervision (140-149)"]
                mon["monitor-01 .141<br/>Prometheus, Alertmanager,<br/>blackbox, Grafana"]
                stress["stress-01 .142<br/>banc de stress : console, Traefik,<br/>workers Docker autoscalés"]
            end
        end
    end

    client -- "HTTPS 443 (HTTP 80 → 301)" --> nat
    client -- "DNS 53 (vue « home »)" --> nat
    nat --> vip
    nat --> dns
    vip -.- lb1
    vip -.- lb2
    lb1 --> web
    lb1 --> sweb
    lb1 --> git
    lb1 --> stg
    lb1 --> mon
    lb1 --> pb
    lb1 --> stress
    stress -- "PromQL (autoscaling)" --> mon
    mon -- "scrape Traefik 8082" --> stress
    ans -- "go-passbolt-cli (HTTPS)" --> vip
    sweb -- "3306" --> dbm
    dbm -- "réplication GTID" --> dbs
    sweb <-. "uploads : bind mount /srv/nexicloud/shop-uploads" .-> hostsvc
    dns -- "forward" --> internet(("Résolveurs publics"))
```

Choix structurants :

| Choix | Raison | Document |
|---|---|---|
| LXC non privilégiés plutôt que VM | Surcoût mémoire minimal sur un node de 9,7 Gio (17 CT en environ 5 Gio réels) | `00-audit.md` |
| Un seul bridge interne sans port physique, NAT sur le host | Seuls les ports listés sont exposés, les CT ne sont pas joignables depuis le LAN | `ip-plan.md`, `infra/proxmox/nat/README.md` |
| HAProxy actif/passif + VIP VRRP | Perte d'un load-balancer : bascule en moins de 5 s | `runbooks/corporate.md` |
| Terminaison TLS sur HAProxy, CA interne | TLD fictif `.sio`. Un seul point de gestion des certificats | `runbooks/https.md` |
| MariaDB maître/esclave GTID | Perte du maître : promotion de l'esclave en quelques minutes, sans perte | `runbooks/shop.md` |
| Gitea + Gitea Actions plutôt que GitLab | GitLab demande au moins 4 Gio de RAM | `choix-serveur-git.md` |
| Prometheus + Grafana plutôt que Zabbix | Plus léger, configuration versionnée | `runbooks/monitoring.md` |

## 2. Chemin d'une requête

```mermaid
sequenceDiagram
    autonumber
    participant C as Client (LAN)
    participant H as Host 192.168.1.222 (DNAT)
    participant L as HAProxy (VIP 10.10.10.110)
    participant W as shop-web-01/02
    participant D as shop-db-master
    participant S as shop-db-slave
    C->>H: https://boutique.nexicloud.sio (443)
    H->>L: DNAT vers VIP:443 (IP client conservée)
    Note over L: TLS 1.2/1.3, limitation 50 req/s par IP<br/>(429 puis ban fail2ban), HSTS + en-têtes
    L->>W: HTTP :80, X-Forwarded-Proto: https<br/>cookie SERVERID (sessions sticky)
    W->>D: SQL :3306 (compte wordpress, pare-feu nftables)
    D-->>S: binlog (réplication GTID, retard < 5 s)
    W-->>L: page HTML
    L-->>C: réponse HTTPS (HTTP/2)
```

## 3. Chaîne CI/CD et exploitation

```mermaid
flowchart LR
    dev["Développeur"] -- "git push develop / main<br/>(SSH 31913 ou HTTPS)" --> git["Gitea git-01"]
    git -- "déclenche" --> ci["act_runner ci-01"]
    ci -- "lint (php -l, hadolint)" --> ci
    ci -- "build image + deploy (SSH, commande forcée)" --> stg["staging-01<br/>docker compose"]
    ci -- "smoke test HTTPS" --> stg
    ci -- "deploy-prod manuel (main)<br/>SSH commande forcée" --> ans["ansible-01<br/>playbook shop_code.yml"]
    ans -- "SSH (clé, nexiadmin)" --> prod["shop-web-01/02"]
    ans -- "SSH : site.yml" --> all["tous les CT"]
    host["Host Proxmox"] -- "ansible.sh (pct exec)" --> ans
```

## 4. Supervision et sauvegardes

```mermaid
flowchart LR
    subgraph mon["monitor-01"]
        prom["Prometheus<br/>rétention 7 j"] --> am["Alertmanager"]
        graf["Grafana<br/>NexiCloud Overview"] --> prom
        bb["blackbox"]
    end
    prom -- "9100" --> ne["node_exporter<br/>17 CT + host"]
    prom -- "8405" --> hap["HAProxy x2"]
    prom -- "9104" --> my["mysqld_exporter x2<br/>(retard de réplication)"]
    prom --> bb -- "sondes HTTPS" --> vip["5 sites via la VIP<br/>+ 4 backends"]
    prom -- "textfile" --> bk["âge des sauvegardes<br/>(host)"]

    subgraph host["Host : /mnt/pve-backup (disque dédié)"]
        vz["vzdump 01:00 / 01:30<br/>16 CT, repeat-missed"]
        dump["dump 00:30 (depuis l'esclave)"]
        bl["binlogs du maître<br/>toutes les 15 min"]
        up["uploads 00:45"]
    end
```

## 5. Matrice des flux

Les flux autorisés en entrée sur les CT filtrés (rôle `firewall`, table nftables `inet nexicloud_fw`, politique `drop`) sont marqués 🔒. Les autres CT n'ont pas encore de filtrage entrant (audit A9).

| Source | Destination | Port | Usage |
|---|---|---|---|
| LAN, Internet (via le host) | VIP 10.10.10.110 | 80 → 301, **443** | Sites Corporate, boutique, Git (web), staging, Grafana, Passbolt et banc de stress (ces quatre derniers : LAN et interne seulement) |
| LAN (via le host) | VIP | 31913 | Git en SSH (HAProxy TCP → `git-01:2222`) |
| LAN (via le host) | VIP | 12256 → 8404 | Stats HAProxy (HTTPS, mot de passe) |
| LAN (via le host) | `dns-01` | 53 TCP/UDP | Résolveur récursif, vue « home » (audit A12) |
| HAProxy (.115, .116) | `corp-web-*` | 80 | Backends Corporate |
| HAProxy | `shop-web-*` | 80 | Frontaux de la boutique |
| HAProxy | `git-01` 🔒 | 3000, 2222 | Gitea web et SSH |
| HAProxy | `staging-01` | 80 | Staging |
| HAProxy | `monitor-01` 🔒 | 3000 | Grafana |
| HAProxy | `passbolt-01` 🔒 | 8080 | Passbolt (Docker, hook forward) |
| HAProxy | `stress-01` 🔒 | 8000 | Console du banc de stress (Docker, hook forward) |
| `monitor-01` | `stress-01` 🔒 | 8082 | Métriques Traefik (scrape 5 s) |
| `stress-01` | `monitor-01` 🔒 | 9090 | API Prometheus (autoscaler) |
| `shop-web-*`, autre base | `shop-db-*` 🔒 | 3306 | Application, réplication |
| `monitor-01` | tous les CT 🔒, host | 9100, 9104, 8405 | Collecte des métriques |
| Host (10.10.10.1) | `monitor-01` 🔒 | 9090, 9093 | Tests (API Prometheus et Alertmanager) |
| `ansible-01`, host | tous les CT 🔒 | 22 | Administration (clé uniquement) |
| `ci-01` | `staging-01`, `ansible-01` | 22 | Déploiement (commandes forcées) |
| Tous les CT | `dns-01` | 53 | Résolution interne |
| Tous les CT | Internet (MASQUERADE) | 80, 443, 123… | Paquets Debian, téléchargements vérifiés, NTP du host |
