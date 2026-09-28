# TASKS.md : PoC NexiCloud

> Suivre les tâches **dans l'ordre**. Appliquer la boucle décrite dans `CLAUDE.md` pour chacune.
> Légende : ⚠️ = point d'arrêt pour validation humaine.

---

## Phase 0 : Initialisation (tag `phase-00-init`)

- [x] **0.1 Audit du node**
  - Relever : `pveversion`, `nproc`, `free -h`, `df -h`, `pvesm status`, `ip -br a`, bridges existants, templates LXC disponibles.
  - Estimer le budget RAM/disque de toute l'infrastructure prévue et le comparer aux ressources disponibles.
  - **Acceptation** : `docs/00-audit.md` existe, avec les ressources, l'estimation et une recommandation (GitLab ou Gitea, par exemple).

- [x] **0.2 Sauvegarde de la configuration du host**
  - Copier `/etc/network/interfaces` et `iptables-save` dans `backups/` avec la date.
  - **Acceptation** : les fichiers existent et ne sont pas vides.

- [x] **0.3 Outillage**
  - Installer : `git`, `gh`, `ansible`, `ansible-lint`, `yamllint`, `shellcheck`, `jq`, `pre-commit`, `gitleaks`.
  - **Acceptation** : chaque outil répond à `--version`.

- [x] **0.4 Création du repo GitHub**
  - `gh auth status`, puis `gh repo create nexicloud-poc --private`.
  - Créer l'arborescence décrite dans `CLAUDE.md`, le `.gitignore` (`.env`, `*.pem`, `*.key`, `.vault_pass`, `backups/*`) et le `.pre-commit-config.yaml` (gitleaks, shellcheck, yamllint).
  - Écrire `tests/lib.sh` (fonctions `pass`, `fail`, `assert_http`, `assert_cmd`) et `tests/run_all.sh`.
  - **Acceptation** : `gh repo view` répond, le premier push est visible sur GitHub, `pre-commit run --all-files` passe.

- [x] **0.5 CI de lint sur GitHub**
  - `.github/workflows/lint.yml` : yamllint, ansible-lint, shellcheck, hadolint.
  - **Acceptation** : le workflow est vert sur GitHub (`gh run list`).

- [x] **0.6 Token API Proxmox**
  - Créer un utilisateur `agent@pve` et un token avec des droits limités aux CT (rôle PVEVMAdmin sur le pool `nexicloud`).
  - **Acceptation** : `pvesh get /nodes` fonctionne avec le token. Le secret du token n'est pas commité.

---

## Phase 1 : Réseau (tag `phase-01-network`)

- [x] **1.1 Plan d'adressage**
  - Rédiger `docs/ip-plan.md` : réseau interne `10.10.10.0/24`, passerelle, CTID, noms d'hôtes et IP de chaque service prévu, ports exposés.
  - **Acceptation** : le document liste tous les CT de `TASKS.md`.

- [x] **1.2 ⚠️ Bridge interne `vmbr1` et NAT**
  - Proposer les modifications, **attendre la validation**, puis appliquer.
  - Ajouter le MASQUERADE dans un fichier de règles séparé, sans écraser celles du professeur.
  - **Acceptation** : `ip a show vmbr1` est UP, l'IP forwarding est actif, et les règles du professeur sont toujours présentes.

- [x] **1.3 Script de création de CT**
  - `infra/proxmox/create_ct.sh <ctid> <hostname> <ram> <disk> [options]` : template Debian 13 (écart validé, voir `docs/00-audit.md`), unprivileged, clé SSH injectée, IP selon le plan.
  - **Acceptation** : le script passe `shellcheck`. Il est idempotent : si le CT existe déjà, il ne fait rien et sort avec le code 0.

- [x] **1.4 CT de test (CTID 100)**
  - **Acceptation** (`tests/phase-01.sh`) : depuis le CT, ping de la passerelle, ping de 1.1.1.1, `apt update` qui passe, et une redirection de port depuis le host qui atteint le CT.

---

## Phase 2 : DNS (tag `phase-02-dns`)

- [x] **2.1 CT `dns-01` (CTID 101) avec Unbound**
  - Zone locale `nexicloud.sio` : `www`, `boutique`, `staging`, `git`, `ci`, `monitor`, plus les noms de chaque CT.
  - Forwarding vers des résolveurs publics pour le reste.
  - **Acceptation** (`tests/phase-02.sh`) :
    - `dig @10.10.10.101 www.nexicloud.sio +short` renvoie l'IP prévue ;
    - `dig @10.10.10.101 debian.org +short` renvoie une IP ;
    - le DNS refuse les requêtes venant de l'extérieur du réseau interne.
  - Écart validé (2026-09-24) : le réseau maison `192.168.1.0/24` est autorisé via `192.168.1.222:53`, avec une vue dédiée (voir `docs/runbooks/dns.md`).

---

## Phase 3 : Ansible (tag `phase-03-ansible`)

- [x] **3.1 Contrôleur Ansible**
  - CT `ansible-01` (CTID 102), ou contrôleur sur le CT de management.
  - Inventaire `ansible/inventory/hosts.yml` avec les groupes `dns`, `corp_web`, `corp_lb`, `shop_web`, `shop_db`, `dev`, `monitoring`.

- [x] **3.2 Rôle `common`**
  - Mises à jour, NTP, résolveur = `dns-01`, utilisateur d'admin, durcissement SSH (pas de root, clé uniquement), `unattended-upgrades`.
  - **Acceptation** (`tests/phase-03.sh`) : `ansible all -m ping` est OK, une seconde exécution du playbook donne `changed=0`, et `ansible-lint` passe.

- [x] **3.3 Reprise du DNS en Ansible**
  - Le rôle `unbound` reproduit la configuration de la tâche 2.1.
  - **Acceptation** : `tests/phase-02.sh` passe toujours.

---

## Phase 4 : Site Corporate haute disponibilité (tag `phase-04-corporate`)

- [x] **4.1 Trois backends Nginx** (`corp-web-01..03`, CTID 111-113)
  - Pages statiques, avec un en-tête `X-Backend: <hostname>` pour pouvoir tracer la répartition.
  - Réglages de performance : gzip, cache navigateur, `worker_connections`.

- [x] **4.2 Deux load-balancers HAProxy + Keepalived** (`corp-lb-01..02`, CTID 115-116)
  - Répartition round-robin avec health checks, page de stats, et IP virtuelle `10.10.10.110` en VRRP.
  - Redirection de port du host vers la VIP (⚠️).
  - **Acceptation** (`tests/phase-04.sh`) :
    - 30 `curl` sur la VIP montrent les 3 valeurs de `X-Backend` ;
    - on stoppe `corp-web-02` : 100 % de réponses 200, puis on le redémarre ;
    - on stoppe `corp-lb-01` : la VIP passe sur `corp-lb-02` en moins de 5 s et le service répond, puis on le redémarre.

- [x] **4.3 Démonstration de scale-out**
  - Playbook `scale_corporate.yml` qui ajoute `corp-web-04` et l'inscrit dans HAProxy.
  - **Acceptation** : le 4e backend apparaît dans la répartition sans interruption de service.

---

## Phase 5 : Boutique LEMP (tag `phase-05-boutique`)

- [x] **5.1 Base de données maître/esclave** (`shop-db-master`, `shop-db-slave`, CTID 121-122)
  - MariaDB, réplication GTID, utilisateur de réplication, binlogs activés, `read_only=ON` sur l'esclave.
  - **Acceptation** (`tests/phase-05.sh`) :
    - `Slave_IO_Running` et `Slave_SQL_Running` valent `Yes`, avec un lag inférieur à 5 s ;
    - une insertion sur le maître est lue sur l'esclave ;
    - une écriture sur l'esclave est refusée.

- [x] **5.2 Deux frontaux web** (`shop-web-01..02`, CTID 123-124)
  - Nginx + PHP-FPM, WordPress + WooCommerce installés via `wp-cli`, avec les produits de démonstration.
  - Les fichiers `wp-content/uploads` sont partagés entre les deux frontaux (NFS ou `lsyncd`) ou externalisés.
  - HAProxy route `boutique.nexicloud.sio` vers ces frontaux (sticky sessions).
  - **Acceptation** : la boutique répond en 200, un produit s'affiche, `wp core is-installed` renvoie 0, et l'arrêt d'un frontal ne coupe pas le service.

---

## Phase 6 : Git (tag `phase-06-git`)

- [x] **6.1 Serveur Git** (`git-01`, CTID 131)
  - GitLab CE si l'audit 0.1 le permet (au moins 6 Go de RAM libres), sinon **Gitea**. Justifier le choix dans `docs/`.
  - **Acceptation** (`tests/phase-06.sh`) : l'interface web répond en 200 sur `git.nexicloud.sio`, et un clone + push SSH d'un repo de test fonctionne depuis un autre CT.

- [x] **6.2 Code de la boutique versionné**
  - Repo interne `shop-theme-plugins`, avec des branches `main` (prod) et `develop` (staging).
  - **Acceptation** : le repo existe et contient un plugin de démonstration.

---

## Phase 7 : Staging et intégration continue (tag `phase-07-ci`)

- [x] **7.1 Hôte Docker de staging** (`staging-01`, CTID 133)
  - CT avec `nesting=1,keyctl=1` (ou une VM si c'est instable), Docker + docker-compose.
  - `docker/boutique/` : compose avec nginx, php-fpm (Dockerfile maison) et mariadb. Dockerfile validé par hadolint.
  - **Acceptation** : `docker compose up -d` démarre la pile, et `staging.nexicloud.sio` répond en 200.

- [x] **7.2 Runner CI** (`ci-01`, CTID 132)
  - GitLab Runner, Jenkins, ou Gitea Actions / Woodpecker selon le choix fait en 6.1.
  - Pipeline : `lint` → `build` (image Docker) → `deploy-staging` (sur `develop`) → `smoke-test`, puis `deploy-prod` en manuel (sur `main`, via Ansible).
  - **Acceptation** (`tests/phase-07.sh`) : un commit sur `develop` déclenche le pipeline, qui passe au vert, et la modification est visible sur le staging en moins de 5 minutes.

---

## Phase 8 : Supervision (tag `phase-08-monitoring`)

- [x] **8.1 Stack de supervision** (`monitor-01`, CTID 141)
  - Au choix, Prometheus + Grafana + Alertmanager, ou Zabbix.
  - Collecte : node_exporter sur tous les CT, exporter HAProxy, exporter MySQL (avec le lag de réplication), sondes HTTP (blackbox).
  - Tableau de bord « NexiCloud Overview » exporté en JSON dans le repo.
  - **Acceptation** (`tests/phase-08.sh`) : toutes les cibles sont UP ; on stoppe `corp-web-01`, une alerte se déclenche en moins de 2 minutes, puis on le redémarre.

---

## Phase 9 : Sauvegardes (tag `phase-09-backup`)

- [x] **9.1 Politique de sauvegarde**
  - `vzdump` planifié de tous les CT (snapshot, rétention 7 jours).
  - `mysqldump` quotidien depuis l'**esclave**, plus l'archivage des binlogs pour permettre une restauration à un instant précis.
  - Documenter RPO/RTO dans `docs/runbooks/sauvegarde-restauration.md`.
  - Écart validé (2026-09-26) : disque de sauvegarde dédié de 65 Go, rétention de 7 jours pour les CT critiques (BDD, Gitea) et de 3 sauvegardes pour les autres (voir le runbook).

- [x] **9.2 Test de restauration**
  - **Acceptation** (`tests/phase-09.sh`) : restaurer le dernier dump dans un CT temporaire, vérifier que le nombre de commandes et de produits est identique à la production, puis détruire le CT temporaire.

---

## Phase 10 : Sécurité (tag `phase-10-security`)

- [x] **10.1 HTTPS**
  - Autorité de certification interne (`step-ca` ou `mkcert`), car `.sio` est un TLD fictif et Let's Encrypt n'est donc pas possible.
  - Terminaison TLS sur HAProxy, redirection HTTP → HTTPS, en-têtes HSTS et de sécurité.
  - **Acceptation** : `curl --cacert ca.pem https://www.nexicloud.sio` renvoie 200, et le HTTP renvoie une 301.
  - Écart validé (2026-09-27) : CA interne créée avec OpenSSL et certificats émis par Ansible (`community.crypto`), plutôt que `step-ca` ou `mkcert` (voir `docs/runbooks/https.md`).

- [x] **10.2 Anti-DDoS**
  - Rate-limiting HAProxy (stick-tables), `fail2ban` avec une jail sur les logs HAProxy/Nginx.
  - **Acceptation** (`tests/phase-10.sh`) : `siege -c 200 -t 30S` depuis le CT de test entraîne le bannissement de l'IP attaquante (visible dans `fail2ban-client status`), pendant qu'un client légitime continue d'obtenir des 200. On débannit ensuite.

- [x] **10.3 Test de montée en charge**
  - `siege` progressif (50, 100, 200 utilisateurs) sur la VIP Corporate, avec le CT de test exclu de fail2ban.
  - **Acceptation** : un rapport `docs/test-reports/charge.md` contient le débit, la latence p95, le taux d'erreurs et des captures des métriques, avant et après le scale-out.

- [x] **10.4 Audit de sécurité**
  - `nmap` depuis l'extérieur et depuis le réseau interne, `lynis audit system` sur chaque CT, recherche des fichiers accessibles en écriture à tous.
  - **Acceptation** : `docs/audit-securite.md` classe les résultats (critique, avertissement, info) avec un plan de remédiation. Les points critiques sont corrigés et le rapport est relancé.

---

## Phase 11 : RGPD et documentation (tag `phase-11-docs`)

- [x] **11.1 RGPD**
  - `docs/rgpd.md` : tableau de correspondance entre les articles (5, 25, 30, 32, 33…) et les mesures en place (chiffrement TLS, sauvegardes, contrôle d'accès, journalisation, rétention, minimisation).
  - **Acceptation** : chaque mesure citée renvoie à un fichier de configuration du repo.

- [x] **11.2 Architecture**
  - `docs/architecture.md` : schéma Mermaid complet (réseau, CT, flux), plus un export draw.io si possible.

- [x] **11.3 README final**
  - Présentation, prérequis, déploiement pas à pas, liste des services et URL, et commande de test globale.
  - **Acceptation** : un lecteur peut redéployer le PoC en suivant uniquement le README.

- [x] **11.4 Runbooks**
  - Au minimum : bascule du load-balancer, perte du maître BDD (promotion de l'esclave), restauration d'une sauvegarde, ajout d'une boutique, ajout d'un backend.

---

## Phase 12 : Preuve de reproductibilité (tag `v1.0`)

- [x] **12.1 ⚠️ Rebuild from scratch**
  - Après validation humaine : sauvegarde complète, destruction de tous les CT (sauf le management), puis redéploiement uniquement depuis le repo (`make deploy` ou `ansible-playbook site.yml`).
  - **Acceptation** : `tests/run_all.sh` est entièrement vert après le redéploiement. Le temps total est mesuré et noté dans le README.
  - Écart validé (2026-09-28) : 4ᵉ tentative autorisée par l'humain au-delà de la limite de 3 (voir `docs/test-reports/phase-12.md`).

- [ ] **12.2 Release**
  - `gh release create v1.0` avec un changelog généré à partir des commits.
