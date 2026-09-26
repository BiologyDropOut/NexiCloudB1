# 00 : Audit du node Proxmox

Date de l'audit : 2026-09-24. Host : `pve`.

## 1. Ressources relevées

| Élément | Valeur |
|---|---|
| Version | `pve-manager/9.2.20` (kernel `7.0.14-19-pve`) |
| Virtualisation | Le node est lui-même une **VM VirtualBox** (`systemd-detect-virt` = `oracle`), donc virtualisation imbriquée |
| CPU | AMD Ryzen 7 5800X, **8 vCPU** (1 thread par cœur) |
| RAM | **9,7 Gio** au total, 7,8 Gio disponibles à vide |
| Swap | 8 Gio (inutilisé) |
| Disque `/` | 35 Go, 26 Go libres |

### Stockage (`pvesm status`)

| Storage | Type | Taille | Libre | Contenu |
|---|---|---|---|---|
| `local` | dir | 34 Gio | 25 Gio | ISO, templates, sauvegardes `vzdump` |
| `local-lvm` | lvmthin | 42 Gio | 42 Gio | disques des CT (thin provisioning) |

### Réseau (`ip -br a`)

| Interface | Adresse | Rôle |
|---|---|---|
| `vmbr0` | 192.168.1.222/24 (gw 192.168.1.1) | Bridge WAN, sur `nic0` |
| `vmbr2` | 172.16.1.1/16 | Bridge interne existant, sans port physique (hors plan du PoC) |
| `tailscale0` | 100.67.158.62/32 | Accès distant Tailscale |
| `ham0` | 25.3.194.86/8 | Accès distant LogMeIn Hamachi |

- **`vmbr1` n'existe pas encore** : il sera créé en tâche 1.2 (10.10.10.0/24).
- `net.ipv4.ip_forward = 1` est déjà actif.
- `/etc/network/interfaces` inclut `source /etc/network/interfaces.d/*`, on peut donc ajouter `vmbr1` sans toucher au bloc généré par PVE.

### Firewall du host

- `iptables` utilise le backend **legacy** (`iptables-legacy`), et le service `nftables` est désactivé. `nft list tables` ne renvoie rien.
- Les seules règles actives sont celles que **Tailscale** injecte (`ts-input`, `ts-forward`, `ts-postrouting`). Toutes les politiques par défaut sont à `ACCEPT`.
- `pve-firewall` et `proxmox-firewall` (backend nftables de PVE 9) sont actifs, mais n'ont chargé aucune table : le firewall est désactivé au niveau du datacenter.
- `/etc/nftables.conf` a été généré par une ancienne exécution de `nft-portfw.sh setup` (commence par `flush ruleset`), mais il n'est **pas chargé** puisque `nftables.service` est désactivé.
- Les scripts nftables de `/root` (`nft-portfw.sh`, `nft-dedup.sh`, `PMX_Scripts/NatRules/mynatrules.sh`) ont été audités. Des versions corrigées sont dans `infra/proxmox/nat/` (voir son `README.md`). Elles n'utilisent qu'une table dédiée `ip portfw` et cohabitent avec les règles iptables-legacy de Tailscale sans les toucher.
- **Décision (2026-09-24)** : les règles NAT/PAT à utiliser sont celles des scripts de l'utilisateur (`/root/nft-portfw.sh`), dans leur version corrigée `infra/proxmox/nat/nft-portfw.sh`. Aucune autre règle « du professeur » n'est à préserver en dehors de celles de Tailscale, qui restent intactes.

### Templates LXC

| Template | État |
|---|---|
| `debian-13-standard_13.1-2` | téléchargé sur `local` |
| `debian-12-standard_12.12-1` | disponible (`pveam available`), **non téléchargé** |

La tâche 1.3 demandait Debian 12. **Décision validée le 2026-09-24 : Debian 13**, voir la section 4.

### Existant

Aucun CT ni aucune VM (`pct list` et `qm list` sont vides), et aucun pool (le pool `nexicloud` sera créé en tâche 0.6).

## 2. Estimation du budget

Les limites sont dimensionnées pour un PoC. En LXC, la RAM est une **limite, pas une réservation** : la consommation réelle est estimée d'après l'usage typique au repos et sous faible charge.

| CTID | Hôte | RAM limite | RAM réelle estimée | Disque |
|---|---|---|---|---|
| 100 | `test-01` | 512 Mo | 150 Mo | 8 Go |
| 101 | `dns-01` | 256 Mo | 60 Mo | 4 Go |
| 102 | `ansible-01` | 1024 Mo | 300 Mo | 8 Go |
| 111-113 | `corp-web-01..03` | 3 × 256 Mo | 3 × 50 Mo | 3 × 4 Go |
| 114 | `corp-web-04` (scale-out) | 256 Mo | 50 Mo | 4 Go |
| 115-116 | `corp-lb-01..02` | 2 × 256 Mo | 2 × 60 Mo | 2 × 4 Go |
| 121-122 | `shop-db-master/slave` | 2 × 768 Mo | 2 × 400 Mo | 2 × 8 Go |
| 123-124 | `shop-web-01..02` | 2 × 768 Mo | 2 × 300 Mo | 2 × 8 Go |
| 131 | `git-01` (Gitea) | 512 Mo | 200 Mo | 8 Go |
| 132 | `ci-01` (runner) | 1024 Mo | 300 Mo | 10 Go |
| 133 | `staging-01` (Docker) | 2048 Mo | 1000 Mo | 16 Go |
| 141 | `monitor-01` (Prometheus + Grafana) | 1536 Mo | 700 Mo | 16 Go |
| **Total** | **15 CT** | **≈ 11,3 Gio** | **≈ 5,0 Gio** | **≈ 126 Go (thin)** |

Un CT temporaire de restauration (phase 9.2) s'ajoute ponctuellement : 512 Mo et 8 Go, détruit après le test.

### Comparaison avec les ressources disponibles

| Ressource | Disponible | Besoin | Verdict |
|---|---|---|---|
| RAM | 7,8 Gio | ≈ 5,0 Gio réels, pics de 6 à 7 Gio (build Docker, tests de charge) | ⚠️ **Tendu**. Le seuil d'arrêt de 15 % de RAM libre (≈ 1,45 Gio) sera approché pendant les phases 7 et 10 |
| RAM (limites cumulées) | 9,7 Gio | 11,3 Gio | Surallocation de 1,17×, acceptable en LXC. Le swap de 8 Gio sert de tampon |
| CPU | 8 vCPU | 1 vCPU par CT, 2 pour `staging-01` et `ci-01` | ✅ OK (surallocation normale) |
| Disque des CT (`local-lvm`) | 42 Gio | 126 Go alloués, ≈ 25 à 30 Go réellement écrits | ✅ OK grâce au thin provisioning, mais à surveiller (`lvs` Data%) |
| Sauvegardes (`local`) | 25 Gio | 15 CT × 7 jours de rétention × ≈ 0,3 à 1 Go compressé | ⚠️ **Risque de saturation**. Il faudra réduire la rétention ou exclure le CT de test |

## 3. Recommandations

1. **Serveur Git : Gitea** (et non GitLab CE). GitLab CE demande au moins 4 Gio de RAM (8 Gio recommandés). Le critère de la tâche 6.1 (au moins 6 Go libres) n'est **pas rempli** : 7,8 Gio sont libres à vide, mais il reste moins de 3 Gio une fois l'infrastructure déployée. Gitea tient en 200 Mo environ. La CI se fera donc avec **Gitea Actions (`act_runner`)** ou Woodpecker.
2. **Supervision : Prometheus + Grafana + Alertmanager** plutôt que Zabbix, qui nécessite un serveur, une base de données et une interface web, donc plus de RAM. La rétention Prometheus sera limitée à 7 jours.
3. **Augmenter la RAM de la VM VirtualBox à 16 Gio si c'est possible** : c'est le principal facteur de risque du PoC. Sans cela, `staging-01` et `ci-01` ne tourneront que pendant les phases 7 et 10, et le CT de test sera arrêté lorsqu'il ne sert pas.
4. **Sauvegardes** : rétention `vzdump` en `keep-last=3` pour les CT non critiques et 7 jours pour les BDD et `git-01`, avec compression `zstd`. On pourrait aussi ajouter un disque dédié aux sauvegardes à la VM. **Mis en œuvre le 2026-09-26** : disque virtuel de 65 Go ajouté (`/dev/sdb`, stockage `backup`), voir `docs/runbooks/sauvegarde-restauration.md`.
5. **Template : Debian 13** plutôt que Debian 12 (section 4). Écart à `TASKS.md` **validé le 2026-09-24**.
6. **Réseau** : créer `vmbr1` via l'API Proxmox (`pvesh create /nodes/<node>/network`), et non dans `/etc/network/interfaces.d/`, car PVE ne gère pas les bridges définis dans les fichiers inclus. C'est ce que fait `infra/proxmox/setup_network.sh`, et faire le NAT avec `infra/proxmox/nat/nft-portfw.sh` (table nftables dédiée, sans `flush ruleset`). Ne pas toucher à `vmbr2`, à Tailscale ni à Hamachi.

## 4. Choix du template : Debian 13 ou Debian 12

| Critère | Debian 12 « bookworm » | Debian 13 « trixie » |
|---|---|---|
| Support de sécurité | ⚠️ Support régulier **terminé depuis juin 2026**. LTS jusqu'en juin 2028, sur un périmètre de paquets réduit | ✅ Stable actuelle, support régulier jusqu'en 2028, puis LTS jusqu'en 2030 |
| Cohérence avec le host | Différente (PVE 9 est basé sur trixie) | ✅ Même base que le host |
| Template disponible | À télécharger | ✅ Déjà présent |
| PHP (WordPress/WooCommerce) | 8.2 | 8.4 : supporté par les versions récentes de WordPress et WooCommerce. Quelques avertissements de dépréciation possibles dans des extensions anciennes |
| MariaDB | 10.11 | 11.8 : la réplication GTID est identique. Les clients s'appellent `mariadb`/`mariadb-dump` (les alias `mysql*` restent disponibles). `SHOW SLAVE STATUS` reste accepté |
| HAProxy / Nginx / Unbound | 2.6 / 1.22 / 1.17 | 3.0 LTS / 1.26 / 1.22 : syntaxe de configuration compatible pour notre usage |
| Sources APT | `sources.list` | Format deb822 (`/etc/apt/sources.list.d/debian.sources`) : les rôles Ansible qui éditent les dépôts doivent le gérer |
| `/tmp` | Sur disque | En `tmpfs` par défaut : il consomme de la RAM du CT, ce qui compte vu le budget serré. On peut le désactiver (`systemctl mask tmp.mount`) dans le rôle `common` |
| Documentation et rôles tiers | Plus de retours d'expérience | Rôles Ansible Galaxy parfois non déclarés pour trixie. Peu gênant, car le PoC écrit ses propres rôles |

**Décision (validée le 2026-09-24)** : Debian 13. En septembre 2026, Debian 12 n'a plus de support de sécurité régulier, ce qui est difficile à défendre pour des données de vente soumises au RGPD (article 32). Les différences de versions n'ont pas d'impact bloquant pour les services prévus. Seul risque : un écart à `TASKS.md` à justifier auprès du correcteur, ce que fait ce document.
