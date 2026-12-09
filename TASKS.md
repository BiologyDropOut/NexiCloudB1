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

- [x] **12.2 Release**
  - `gh release create v1.0` avec un changelog généré à partir des commits.

---

## Phase 13 : Coffre de mots de passe Passbolt (tag `phase-13-passbolt`)

Demande du client (2026-11-29) : une plateforme Passbolt où sont enregistrés tous les mots de passe du PoC, avec un suivi de l'avancement sur GitHub (milestone « Phase 13 : Passbolt », une issue par tâche).

- [x] **13.1 Serveur Passbolt** (`passbolt-01`, CTID 103)
  - Passbolt CE dans l'image Docker officielle épinglée, avec MariaDB, déployé par Ansible. Le dépôt Debian de Passbolt ne fournit pas de version propre à Debian 13.
  - HTTPS sur `https://passbolt.nexicloud.sio` via HAProxy (certificat de la CA interne), **réservé au réseau maison et au réseau interne** (403 sinon). Aucun nouveau port exposé.
  - Pare-feu nftables (rôle `firewall`), sauvegarde `vzdump` dans le job des CT critiques, et sonde blackbox.
  - **Acceptation** (`tests/phase-13.sh`) : `healthcheck/status.json` répond 200 depuis `test-01`, le healthcheck Passbolt ne signale aucune erreur, 403 depuis un autre réseau, et `changed=0` à la 2ᵉ exécution.

- [x] **13.2 Comptes**
  - Administrateur humain `paulrousseliere@orange.fr` : lien d'inscription remis directement (pas de SMTP). L'inscription se fait dans le navigateur, avec l'extension Passbolt (la clé privée est générée sur le poste).
  - Compte technique `ansible@nexicloud.sio`, rôle `user` (moindre privilège : suffisant pour créer, partager et mettre à jour des secrets) : sa clé GPG est générée sur `ansible-01` et ne le quitte pas. Sa phrase de passe est dans le vault.
  - **Acceptation** : les deux comptes sont actifs, et le compte technique se connecte avec `go-passbolt-cli`.

- [x] **13.3 Import de tous les mots de passe**
  - Playbook `passbolt_sync.yml` : tous les secrets du vault Ansible, le token API Proxmox et le mot de passe du vault, rangés dans un dossier « NexiCloud PoC » et partagés avec l'administrateur humain (propriétaire).
  - **Acceptation** : chaque secret attendu existe une seule fois dans Passbolt, un secret déchiffré est identique à celui du vault, et une 2ᵉ exécution ne change rien.

- [x] **13.4 Documentation et non-régression**
  - Runbook `docs/runbooks/passbolt.md` (accès, extension, sauvegarde et restauration, rotation d'un secret). Mise à jour du README, du plan d'adressage, de l'architecture et du document RGPD.
  - **Acceptation** : `tests/run_all.sh` entièrement vert (phases 0 à 13). Issues GitHub fermées et milestone terminé.

## Phase 14 : Banc de stress et autoscaling Docker (tag `phase-14-stress`)

Demande du client (2026-11-29) : une page qui permet de stresser l'infrastructure, avec une vue en temps réel des conteneurs Docker créés puis supprimés selon les requêtes, en s'appuyant sur la supervision existante. Le suivi se fait sur GitHub (milestone « Phase 14 : Banc de stress », une issue par tâche).

- [x] **14.1 Plateforme du banc** (`stress-01`, CTID 142)
  - CT Docker. Traefik épinglé découvre les workers par label et expose ses métriques à Prometheus (scrape toutes les 5 s).
  - La console web est réservée au réseau maison et au réseau interne, sur `https://stress.nexicloud.sio`, via HAProxy (403 sinon), avec authentification. Aucun nouveau port exposé.
  - Pare-feu : la console n'est joignable que par HAProxy, les métriques que par `monitor-01`. Le CT est sauvegardé par `vzdump` (job standard) et surveillé par une sonde blackbox.
  - **Acceptation** (`tests/phase-14.sh`) : la console est saine et joignable depuis `test-01` (TLS vérifié), elle répond 401 sans mot de passe et 403 depuis un autre réseau. Prometheus collecte Traefik. On obtient `changed=0` à la 2ᵉ exécution.

- [x] **14.2 Autoscaling piloté par Prometheus**
  - Toutes les 4 s, la console lit dans Prometheus le débit servi par Traefik et vise `ceil(débit / cible par réplica)` réplicas, entre un min et un max.
  - Montée immédiate. Descente après un délai : drain (SIGTERM, healthcheck en échec, sortie de Traefik), puis suppression du conteneur.
  - Garde-fous : plafonds de réplicas, de débit et de durée, et arrêt de la charge si la RAM disponible du node passe sous 15 %.
  - **Acceptation** : sous charge, le nombre de réplicas augmente. Après la charge, il redescend au minimum. Il n'y a aucun conteneur orphelin.

- [x] **14.3 Page temps réel**
  - Profils de charge : palier, rampe, pic, vagues. Grille des conteneurs avec leur état (démarrage, prêt, drain, supprimé), leur CPU, leur RAM et leur débit. Courbes du débit, des réplicas, de la latence p95 et du CPU, avec un journal des événements Docker (flux SSE).
  - **Acceptation** : le flux SSE émet l'état complet, avec les conteneurs, les mesures Prometheus et les événements.

- [x] **14.4 Documentation et non-régression**
  - Runbook `docs/runbooks/banc-de-stress.md`. Mise à jour du README, du plan d'adressage, de l'architecture et du rapport de tests.
  - **Acceptation** : `tests/run_all.sh` entièrement vert. Issues fermées et milestone terminé.

## Phase 15 : Schéma de l'infrastructure (tag `phase-15-schema`)

Demande du client (2026-12-09) : un schéma de l'infrastructure Proxmox consultable sur une page web, protégée par des identifiants rangés dans le coffre Passbolt (compte `RootPaul2`).

- [x] **15.1 Page du schéma**
  - Page statique (`ansible/roles/haproxy/files/infra/`) : schéma SVG du réseau et des 19 CT par zone, tableaux des CT, des sites HAProxy, des ports redirigés et du stockage.
  - Servie par HAProxy (`http-request return`) sur `https://infra.nexicloud.sio`, réservée au réseau maison et au réseau interne (403 sinon), avec authentification Basic (`userlist`, hash SHA-512 calculé sur les load-balancers). Pas de nouveau CT ni de nouveau port. Nom DNS (vues interne et maison) et SAN du certificat ajoutés.
  - **Acceptation** (`tests/phase-15.sh`) : 401 sans mot de passe ou avec un mauvais, 200 avec, 403 depuis un autre réseau. Pas de mot de passe en clair sur les load-balancers. Chaque CT de `cts.list` figure sur le schéma. On obtient `changed=0` à la 2ᵉ exécution.

- [x] **15.2 Identifiants dans Passbolt**
  - `vault_infra_map_password` (règles du générateur Passbolt : 18 caractères, 4 classes) dans le vault, importé par `passbolt_sync.yml` dans le dossier « NexiCloud PoC », avec l'utilisateur et l'URL, et partagés avec l'administrateur.
  - **Acceptation** : le secret existe une seule fois, il est identique au vault et l'administrateur en est propriétaire. Runbook `docs/runbooks/schema-infra.md`. `tests/run_all.sh` entièrement vert.
