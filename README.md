# NexiCloud : PoC d'infrastructure

Proof of Concept de la nouvelle infrastructure de **NexiCloud**, réalisé par **ArchiSIO** sur un node Proxmox VE unique. Il démontre une plateforme **hautement disponible, sécurisée, maintenable et reproductible** pour les micro-boutiques WordPress/WooCommerce de NexiCloud et pour son site Corporate. **Tout est décrit en code dans ce dépôt**, et un seul script redéploie l'ensemble.

| Besoin de NexiCloud | Réponse du PoC |
|---|---|
| Site Corporate surchargé (600 000 visiteurs/jour) | 4 backends Nginx derrière 2 HAProxy en haute disponibilité (VIP VRRP). ≈ 845 req/s mesurées, soit 6 fois le pic estimé ([rapport de charge](docs/test-reports/charge.md)) |
| Boutiques difficiles à maintenir | WooCommerce sur 2 frontaux identiques, code versionné dans Gitea, CI/CD avec staging Docker et déploiement en production par Ansible |
| Pas de sauvegarde temps réel | Réplication MariaDB GTID, binlogs archivés toutes les 15 min (RPO 15 min), `vzdump` quotidien, test de restauration automatisé |
| Pas de versioning, pas de CI, pas de gestion de configuration | Git (GitHub + Gitea), GitHub Actions (lint) et Gitea Actions (pipeline), Ansible pour les 17 CT |
| Données de vente sensibles (RGPD) | HTTPS partout, filtrage des CT sensibles, secrets chiffrés, rétentions définies ([RGPD](docs/rgpd.md), [audit de sécurité](docs/audit-securite.md)) |

Documents de référence : [architecture](docs/architecture.md) (schémas et matrice des flux) · [plan d'adressage](docs/ip-plan.md) · [audit du node](docs/00-audit.md) · [tâches et critères d'acceptation](TASKS.md) · [rapports de tests](docs/test-reports/) · [instructions de l'agent](CLAUDE.md).

## Architecture en bref

```
LAN / Internet ──► 192.168.1.222 (host Proxmox, DNAT 80/443/53/31913/12256)
                        │
                 vmbr1 10.10.10.0/24 (réseau interne, 17 CT LXC Debian 13)
                        │
          VIP 10.10.10.110 : corp-lb-01/02 (HAProxy + Keepalived, TLS, anti-DDoS)
            ├── www      → corp-web-01..04 (Nginx)
            ├── boutique → shop-web-01/02 (WooCommerce) → shop-db-master ─GTID─► shop-db-slave
            ├── git      → git-01 (Gitea) ◄── ci-01 (runner) ──► staging-01 (Docker)
            └── monitor  → monitor-01 (Prometheus, Alertmanager, Grafana)
          dns-01 (Unbound) · ansible-01 (contrôleur) · test-01 (outils de test)
```

## Prérequis

1. **Node Proxmox VE 9** (testé sur 9.2, dans une VM VirtualBox) : 8 vCPU, **10 Gio de RAM** au minimum, 100 Go de disque système, plus un **second disque d'au moins 60 Go** pour les sauvegardes. L'utilisateur est `root` sur le host.
2. **Dépôt** : `git clone git@github.com:BiologyDropOut/NexiCloudB1.git /root/NexiCloudB1` (dépôt privé : clé SSH autorisée sur GitHub).
3. **Mot de passe du vault Ansible**, transmis hors du dépôt par l'équipe ArchiSIO. Il déchiffre tous les secrets (`ansible/group_vars/all/vault.yml`) :
   ```bash
   install -d -m 700 /root/.config/nexicloud
   install -m 600 /dev/stdin /root/.config/nexicloud/vault_pass <<< 'le-mot-de-passe'
   ln -sf /root/.config/nexicloud/vault_pass /root/.vault_pass
   ```
4. **Clé SSH du host** : `/root/.ssh/id_rsa.pub`. Si elle n'existe pas : `ssh-keygen -t rsa -b 4096 -N '' -f /root/.ssh/id_rsa`.
5. **Template Debian 13** :
   ```bash
   pveam update && pveam download local debian-13-standard_13.1-2_amd64.tar.zst
   ```
6. **Disque de sauvegarde**, par exemple `/dev/sdb`. ⚠️ Le formatage efface le disque : vérifier d'abord qu'il est vide avec `lsblk` et `wipefs -n /dev/sdb`.
   ```bash
   mkfs.ext4 -L pve-backup /dev/sdb
   mkdir -p /mnt/pve-backup
   echo 'LABEL=pve-backup /mnt/pve-backup ext4 defaults,nofail 0 2' >> /etc/fstab
   mount /mnt/pve-backup
   pvesm add dir backup --path /mnt/pve-backup --content backup --is_mountpoint yes
   ```

## Déploiement pas à pas

Tout se lance **depuis le host, en root, à la racine du dépôt** :

```bash
cd /root/NexiCloudB1
DEPLOY_NETWORK=1 make deploy     # 1er déploiement : crée aussi le réseau (voir ci-dessous)
make test                        # vérifie tout (≈ 25 min)
```

`make deploy` (`infra/proxmox/deploy.sh`) est **idempotent** : relancé sur un PoC déjà en place, il ne change rien. Relancé après la perte de CT, il ne reconstruit que ce qui manque. Il enchaîne :

| Étape | Script | Ce qui est fait |
|---|---|---|
| 1 | `install_tools.sh`, `setup_time.sh` | Outillage du host (ansible, linters, jq, gh…) et chrony (les CT utilisent l'horloge du host) |
| 1 | `setup_network.sh` | Bridge interne `vmbr1` (10.10.10.1/24), NAT et redirections de [`nat/port-forwards.list`](infra/proxmox/nat/port-forwards.list), sans toucher aux autres règles du host. ⚠️ **Modification du réseau du host** : lancée seulement avec `DEPLOY_NETWORK=1`, après relecture de `infra/proxmox/setup_network.sh --dry-run`. Si le réseau est déjà conforme, l'étape est sautée |
| 1 | `create_api_token.sh` | Pool `nexicloud`, utilisateur `agent@pve` et token API à droits limités (le secret est écrit hors du dépôt) |
| 2 | `create_ct.sh` | `dns-01` en premier : tous les autres CT résolvent par lui |
| 3 | `bootstrap_ansible.sh` | Contrôleur `ansible-01` (dépôt monté en lecture seule, clé SSH générée dans le CT), et copie du mot de passe du vault |
| 4 | `create_ct.sh` ([`cts.list`](infra/proxmox/cts.list)), `setup_shop_storage.sh` | Les 15 autres CT (non privilégiés, IP selon le CTID), et le partage des uploads de la boutique |
| 5 | `playbooks/bootstrap.yml` | Premier accès root aux nouveaux CT (compte `nexiadmin`, prérequis) |
| 6 | `create_ca.sh`, `setup_host_monitoring.sh` | CA interne (déjà présente dans le dépôt et le vault : simplement réutilisée) et exporter du host |
| 7 | `playbooks/site.yml` | Configuration complète des 17 CT : durcissement, DNS, Corporate, boutique, Gitea, staging, CI, supervision, pare-feu |
| 8 | `setup_backup.sh` | Jobs `vzdump`, dumps, binlogs et uploads (timers systemd) |

Commandes utiles après le déploiement :

```bash
infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml   # ré-appliquer la configuration
infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml --limit shop_web
make lint                                                       # mêmes contrôles que la CI
make audit                                                      # lynis sur tous les CT
make dossier                                                    # dossier technique complet en PDF (doc, correctifs, commandes, historique, code)
```

Pour contribuer : `pre-commit install` (gitleaks, shellcheck, yamllint, hadolint), puis des commits au format *Conventional Commits*.

## Services et URL

Les noms `*.nexicloud.sio` sont résolus par `dns-01`. Depuis le réseau maison, utiliser `192.168.1.222` comme serveur DNS, ou ajouter les noms dans le fichier `hosts` du poste en pointant vers `192.168.1.222`. **Importer d'abord la CA interne** [`ansible/pki/nexicloud-ca.pem`](ansible/pki/nexicloud-ca.pem) dans le navigateur (voir [runbook HTTPS](docs/runbooks/https.md)). Les mots de passe sont dans le vault : `ansible-vault view ansible/group_vars/all/vault.yml`.

| Service | URL / accès | Hôte(s) | Runbook |
|---|---|---|---|
| Site Corporate | https://www.nexicloud.sio | `corp-lb-01..02` → `corp-web-01..04` | [corporate](docs/runbooks/corporate.md) |
| Boutique WooCommerce | https://boutique.nexicloud.sio (admin : `/wp-admin/`, compte `shopadmin`) | `shop-web-01..02`, `shop-db-master`, `shop-db-slave` | [shop](docs/runbooks/shop.md), [ajout d'une boutique](docs/runbooks/ajout-boutique.md) |
| Git (Gitea) | https://git.nexicloud.sio, SSH `ssh://git@git.nexicloud.sio:31913/…` | `git-01` | [git](docs/runbooks/git.md) |
| Staging + CI/CD | https://staging.nexicloud.sio (réseau maison et interne seulement) | `staging-01`, `ci-01` | [ci](docs/runbooks/ci.md) |
| Supervision (Grafana) | https://monitor.nexicloud.sio, tableau « NexiCloud Overview » (réseau maison et interne seulement) | `monitor-01` | [monitoring](docs/runbooks/monitoring.md) |
| Coffre de mots de passe (Passbolt) | https://passbolt.nexicloud.sio (réseau maison et interne seulement, extension navigateur Passbolt) | `passbolt-01` | [passbolt](docs/runbooks/passbolt.md) |
| Banc de stress | https://stress.nexicloud.sio, compte `admin` (réseau maison et interne seulement) : tests de charge, workers Docker autoscalés d'après Prometheus, vue temps réel | `stress-01` | [banc-de-stress](docs/runbooks/banc-de-stress.md) |
| Stats HAProxy | https://192.168.1.222:12256 (compte `admin`) | load-balancer actif | [corporate](docs/runbooks/corporate.md) |
| DNS | `192.168.1.222:53` (réseau maison), `10.10.10.101:53` (interne) | `dns-01` | [dns](docs/runbooks/dns.md) |
| Ansible | `infra/proxmox/ansible.sh …` depuis le host | `ansible-01` | [ansible](docs/runbooks/ansible.md) |
| Sauvegardes | `/mnt/pve-backup` sur le host, jobs `vzdump` à 01:00 et 01:30, binlogs toutes les 15 min | host | [sauvegarde-restauration](docs/runbooks/sauvegarde-restauration.md) |
| Sécurité | TLS et CA interne, limitation de débit et fail2ban, pare-feu des CT sensibles | `corp-lb-*`, `monitor-01`, `shop-db-*`, `git-01` | [https](docs/runbooks/https.md), [anti-ddos](docs/runbooks/anti-ddos.md), [audit](docs/audit-securite.md) |

**Runbooks d'exploitation** (tâche 11.4) : [bascule du load-balancer](docs/runbooks/corporate.md#bascule-du-load-balancer) · [perte du maître BDD](docs/runbooks/shop.md#perte-du-maître-bdd--promotion-de-lesclave) · [restauration d'une sauvegarde](docs/runbooks/sauvegarde-restauration.md) · [ajout d'une boutique](docs/runbooks/ajout-boutique.md) · [ajout d'un backend](docs/runbooks/corporate.md#ajouter-un-backend-scale-out).

## Tests

```bash
make test                 # = tests/run_all.sh : toutes les phases, code retour 0 si tout est vert
tests/phase-05.sh         # une seule phase
tests/load/charge.sh      # test de montée en charge (manuel, ≈ 10 min)
```

Chaque script affiche `[PASS]` ou `[FAIL]` pour chaque vérification. Les tests de bascule (arrêt d'un backend, d'un load-balancer, d'un frontal) remettent le système dans son état initial. Pour lancer une longue série sans dépendre du terminal : `systemd-run --unit=nexicloud-run-all --working-directory=$PWD tests/run_all.sh`.

## Reproductibilité (tâche 12.1)

Le 2026-09-28, les 16 CT du PoC (tous sauf `ansible-01`) ont été **détruits puis reconstruits uniquement depuis ce dépôt** avec `make deploy`, et `make test` est ensuite entièrement vert. Détail : [rapport de la phase 12](docs/test-reports/phase-12.md).

| Mesure | Temps |
|---|---|
| Sauvegarde complète avant destruction (`vzdump` des 16 CT) | 4 min |
| Destruction des 16 CT | 1 min |
| **Déploiement complet en un passage** (`make deploy`, 16 CT créés et configurés, estimation d'après les journaux) | **≈ 40 à 45 min** |
| Délai réel de la reconstruction, corrections des défauts de reproductibilité comprises | 68 min |
| Vérification complète (`make test`, phases 0 à 11) | ≈ 17 min |

La reconstruction a révélé 5 défauts, tous corrigés dans le code : l'ordre DNS au démarrage, la reprise après un échec, les clés SSH des CT recréés, le stockage des commandes WooCommerce et un test Grafana non reproductible.

## Limites connues du PoC

Un seul node, donc aucune tolérance à sa panne. Sauvegardes sur la même machine, non chiffrées. Journaux non centralisés. Les points ouverts et leur plan de remédiation sont dans l'[audit de sécurité](docs/audit-securite.md#plan-de-remédiation) et le [document RGPD](docs/rgpd.md#points-à-traiter-avant-la-production).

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
| 11 : RGPD et documentation | ✅ terminée (tag `phase-11-docs`) |
| 12 : Reproductibilité | ✅ terminée (release `v1.0`) |
| 13 : Passbolt | ✅ terminée (tag `phase-13-passbolt`) |
| 14 : Banc de stress | ✅ terminée (tag `phase-14-stress`) |
| 15 : Schéma de l'infrastructure | ✅ terminée (tag `phase-15-schema`), `https://infra.nexicloud.sio`, runbook [schema-infra](docs/runbooks/schema-infra.md) |
