# NexiCloud : PoC d'infrastructure

Proof of Concept de la nouvelle infrastructure de **NexiCloud**, réalisé par **ArchiSIO** sur un node Proxmox VE unique. Tout le PoC est décrit en code dans ce dépôt.

- Instructions de l'agent : [`CLAUDE.md`](CLAUDE.md)
- Tâches et critères d'acceptation : [`TASKS.md`](TASKS.md)
- Audit du node : [`docs/00-audit.md`](docs/00-audit.md)

## Prérequis

Node Proxmox VE 9, puis installation de l'outillage :

```bash
infra/proxmox/install_tools.sh
pre-commit install
```

## Tests

```bash
tests/run_all.sh        # toutes les phases
tests/phase-00.sh       # une phase
```

## Services

| Service | Hôte | Adresse | Runbook |
|---|---|---|---|
| Contrôleur Ansible | `ansible-01` (102) | `10.10.10.102`, lancé depuis le host avec `infra/proxmox/ansible.sh` | [`docs/runbooks/ansible.md`](docs/runbooks/ansible.md) |
| Site Corporate (Nginx ×4, HAProxy + Keepalived ×2) | `corp-web-01..04`, `corp-lb-01..02` | `https://www.nexicloud.sio` (VIP `10.10.10.110`, host `:443`, `:80` redirige en 301), stats `:12256` | [`docs/runbooks/corporate.md`](docs/runbooks/corporate.md) |
| Boutique WooCommerce (Nginx + PHP-FPM ×2, MariaDB maître/esclave) | `shop-web-01..02`, `shop-db-master`, `shop-db-slave` | `https://boutique.nexicloud.sio` (via la VIP, sessions sticky) | [`docs/runbooks/shop.md`](docs/runbooks/shop.md) |
| Git interne (Gitea) | `git-01` (131) | `https://git.nexicloud.sio/`, SSH `git.nexicloud.sio:31913` | [`docs/runbooks/git.md`](docs/runbooks/git.md) |
| Staging Docker + CI/CD (Gitea Actions) | `staging-01` (133), `ci-01` (132) | `https://staging.nexicloud.sio` (réseau maison et interne uniquement) | [`docs/runbooks/ci.md`](docs/runbooks/ci.md) |
| Supervision (Prometheus, Alertmanager, Grafana) | `monitor-01` (141) | `https://monitor.nexicloud.sio` (réseau maison et interne uniquement) | [`docs/runbooks/monitoring.md`](docs/runbooks/monitoring.md) |
| Anti-DDoS (limitation HAProxy, fail2ban) | `corp-lb-01..02` | 429 au-delà de 50 req/s par IP, ban nftables de 10 min | [`docs/runbooks/anti-ddos.md`](docs/runbooks/anti-ddos.md) |
| Pare-feu des CT sensibles (nftables) | `monitor-01`, `shop-db-*`, `git-01` | Seuls les flux nécessaires, rôle `firewall` | [`docs/audit-securite.md`](docs/audit-securite.md) |
| DNS (Unbound), zone `nexicloud.sio` | `dns-01` (101) | `10.10.10.101:53` (interne), `192.168.1.222:53` (réseau maison, vue dédiée) | [`docs/runbooks/dns.md`](docs/runbooks/dns.md) |
| Sauvegardes (`vzdump`, dumps MariaDB, binlogs, uploads) | host, disque dédié `/mnt/pve-backup` | `infra/proxmox/setup_backup.sh`, jobs `vzdump` à 01:00 et 01:30, binlogs toutes les 15 min | [`docs/runbooks/sauvegarde-restauration.md`](docs/runbooks/sauvegarde-restauration.md) |

Tous les sites sont servis en **HTTPS** par HAProxy, avec un certificat de l'autorité interne `ansible/pki/nexicloud-ca.pem`, à importer dans le navigateur ou à passer à `curl --cacert` (voir [`docs/runbooks/https.md`](docs/runbooks/https.md)).

Réseau interne `10.10.10.0/24` sur `vmbr1`, NAT et redirections de ports via [`infra/proxmox/nat/`](infra/proxmox/nat/README.md). Plan complet : [`docs/ip-plan.md`](docs/ip-plan.md).

## État d'avancement

| Phase | État |
|---|---|
| 0 : Initialisation | ✅ terminée (tag `phase-00-init`) |
| 1 : Réseau | ✅ terminée (tag `phase-01-network`) |
| 2 : DNS | ✅ terminée (tag `phase-02-dns`) |
| 3 : Ansible | ✅ terminée (tag `phase-03-ansible`) |
| 4 : Corporate HA | ✅ terminée (tag `phase-04-corporate`) |
| 5 : Boutique | ✅ terminée (tag `phase-05-boutique`) |
| 6 : Git | ✅ terminée (tag `phase-06-git`) |
| 7 : Staging et CI | ✅ terminée (tag `phase-07-ci`) |
| 8 : Supervision | ✅ terminée (tag `phase-08-monitoring`) |
| 9 : Sauvegardes | ✅ terminée (tag `phase-09-backup`) |
| 10 : Sécurité | ✅ terminée (tag `phase-10-security`) |
| 11 et 12 | ⬜ à faire |
