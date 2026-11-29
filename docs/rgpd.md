# RGPD : correspondance entre les articles et les mesures du PoC (tâche 11.1)

NexiCloud (responsable de traitement) vend des micro-boutiques WooCommerce. Les commandes contiennent des **données personnelles de clients** : identité, adresses, téléphone, e-mail, historique d'achat. ArchiSIO, qui conçoit et exploite l'infrastructure, agit en **sous-traitant** (article 28). Ce document relie chaque exigence du RGPD aux mesures techniques **effectivement en place dans le dépôt**. Chaque mesure pointe vers le fichier de configuration qui l'implémente, et `tests/phase-11.sh` vérifie que ces fichiers existent.

Les limites connues sont signalées par ⚠️. Elles renvoient aux avertissements de l'audit (`docs/audit-securite.md`) et doivent être traitées avant la mise en production.

## Traitement concerné (base du registre, article 30)

| Élément | Contenu |
|---|---|
| Traitement | Vente en ligne sur les micro-boutiques NexiCloud (gestion des commandes, des comptes clients, livraison, facturation) |
| Responsable / sous-traitant | NexiCloud / ArchiSIO (hébergement, exploitation, sauvegardes) |
| Personnes concernées | Clients et prospects des boutiques, administrateurs des boutiques |
| Catégories de données | Identité, coordonnées (adresse postale, e-mail, téléphone), commandes, adresse IP de connexion (journaux). **Aucune donnée bancaire** : le paiement est délégué à un prestataire (PSP) |
| Localisation | Base `wordpress` sur `shop-db-master` (10.10.10.121), répliquée sur `shop-db-slave` (10.10.10.122), sauvegardes sur le disque dédié du node |
| Destinataires | Personnel habilité de NexiCloud (administration WooCommerce), ArchiSIO (administration technique) |
| Durées de conservation techniques | Sauvegardes 7 jours, binlogs 8 jours, journaux 6 mois, métriques 7 jours (voir l'article 5-1-e). La durée de conservation des commandes elle-même (obligation comptable de 10 ans) relève de NexiCloud et de la configuration de WooCommerce |
| Mesures de sécurité | Tableau ci-dessous |

## Correspondance entre les articles et les mesures

| Article | Exigence | Mesure en place | Fichier(s) de configuration |
|---|---|---|---|
| **5-1-c** Minimisation | Ne traiter que les données nécessaires | Le staging tourne sur une **boutique de démonstration** (données fictives créées par `wp-cli`) : aucune donnée de production n'est copiée hors de la production | `ansible/roles/staging_boutique/tasks/wordpress.yml`, `docker/boutique/compose.yaml` |
| 5-1-c | | Le dump quotidien ne porte que sur la base de la boutique (`--databases wordpress`), sans les autres bases ni les comptes | `infra/proxmox/files/backup/nexicloud-backup.sh` |
| 5-1-c | | La supervision ne collecte que des métriques techniques (aucune donnée client dans Prometheus) | `ansible/roles/monitoring/templates/prometheus.yml.j2` |
| **5-1-e** Limitation de la conservation | Durées de conservation définies | Journaux système (IP de connexion) : **6 mois**, 200 Mo au plus par CT | `ansible/roles/common/tasks/journald.yml`, `ansible/roles/common/defaults/main.yml` |
| 5-1-e | | Sauvegardes : `vzdump` 7 jours (bases) ou 3 sauvegardes (autres CT), dumps 7 jours, binlogs 8 jours, avec purge automatique | `infra/proxmox/setup_backup.sh`, `infra/proxmox/files/backup/nexicloud-backup.sh`, `ansible/roles/mariadb/defaults/main.yml` |
| 5-1-e | | Métriques : 7 jours | `ansible/roles/monitoring/defaults/main.yml` |
| **5-1-f** Intégrité et confidentialité | Protection contre l'accès non autorisé, la perte et la destruction | Voir l'article 32, ligne par ligne | — |
| **25** Protection dès la conception et par défaut | Paramètres protecteurs par défaut | **HTTPS partout**, avec redirection 301 et HSTS : aucune donnée ne transite en clair entre le client et la plateforme | `ansible/roles/haproxy/templates/haproxy.cfg.j2` |
| 25 | | **Filtrage par défaut** (politique `drop`) des CT qui hébergent les données et la supervision : seuls les flux nécessaires sont ouverts | `ansible/roles/firewall/templates/nexicloud-fw.nft.j2`, `ansible/group_vars/shop_db.yml`, `ansible/group_vars/monitoring.yml` |
| 25 | | Services internes (staging, supervision) **fermés à Internet** (403 hors réseau maison et interne) | `ansible/roles/haproxy/defaults/main.yml` |
| 25 | | Gitea : inscription désactivée, connexion obligatoire pour tout voir. WordPress : aucune installation ni modification de code depuis l'administration | `ansible/roles/gitea/templates/app.ini.j2`, `ansible/roles/shop_web/templates/wp-config.php.j2` |
| **28** Sous-traitant | Garanties techniques et traçabilité du sous-traitant | Toute l'infrastructure est décrite en code versionné et revu (Git, CI), ce qui rend auditable ce qu'ArchiSIO a mis en place | `ansible/playbooks/site.yml`, `.github/workflows/lint.yml` |
| **30** Registre | Registre des activités de traitement | Base du registre ci-dessus (à compléter par le DPO de NexiCloud) | `docs/rgpd.md` |
| **32-1-a** Chiffrement | Chiffrement des données | En transit : TLS 1.2+ (suites AEAD), certificats d'une CA interne à contraintes de nom | `ansible/roles/haproxy/templates/haproxy.cfg.j2`, `ansible/roles/haproxy/tasks/tls.yml`, `infra/proxmox/create_ca.sh` |
| 32-1-a | | Secrets (mots de passe de la base, clé de la CA, tokens) **chiffrés** dans le vault Ansible, et détection des secrets avant chaque commit | `ansible/group_vars/all/vault.yml`, `.pre-commit-config.yaml` |
| 32-1-a | | ⚠️ **Pas de chiffrement au repos** des bases ni des sauvegardes, et flux internes HAProxy → frontaux en clair (audit A8, A11) | — |
| **32-1-b** Confidentialité, intégrité, disponibilité, résilience | Contrôle d'accès | SSH par clé uniquement, root interdit, redirections SSH désactivées. Compte d'administration dédié | `ansible/roles/common/templates/sshd_hardening.conf.j2`, `ansible/roles/common/tasks/admin_user.yml` |
| 32-1-b | | Base : port 3306 réservé aux frontaux et à la réplication, comptes limités au réseau interne, esclave en lecture seule | `ansible/group_vars/shop_db.yml`, `ansible/roles/mariadb/tasks/master.yml`, `ansible/roles/mariadb/templates/60-nexicloud.cnf.j2` |
| 32-1-b | | API Proxmox : token dédié à droits limités au pool du PoC | `infra/proxmox/create_api_token.sh` |
| 32-1-b | | Protection contre les attaques : limitation de débit et bannissement automatique (fail2ban) | `ansible/roles/haproxy/templates/haproxy.cfg.j2`, `ansible/roles/fail2ban/templates/nexicloud.local.j2`, `ansible/roles/fail2ban/files/haproxy-ratelimit.conf` |
| 32-1-b | Gestion des secrets | Tous les secrets du PoC sont rangés dans **Passbolt** : chiffrement OpenPGP de bout en bout, accès réservé au réseau maison et interne, administrateur nommé, compte technique à moindre privilège. Le vault Ansible reste la source et Passbolt est synchronisé de façon idempotente. Seules données personnelles concernées : l'adresse e-mail de l'administrateur | `ansible/playbooks/passbolt_accounts.yml`, `ansible/playbooks/passbolt_sync.yml`, `ansible/roles/passbolt/templates/compose.yaml.j2`, `docs/runbooks/passbolt.md` |
| 32-1-d | Tests de charge | Banc de stress : vérification de la tenue en charge et de l'autoscaling, sans aucune donnée client (requêtes synthétiques) | `docker/stress/`, `tests/phase-14.sh` |
| 32-1-b | | Correctifs de sécurité appliqués automatiquement | `ansible/roles/common/tasks/unattended_upgrades.yml` |
| 32-1-b | Disponibilité et résilience | Deux load-balancers avec VIP (VRRP), plusieurs frontaux, base répliquée (GTID), résistante aux coupures (`sync_binlog`, `relay_log_recovery`) | `ansible/roles/keepalived/templates/keepalived.conf.j2`, `ansible/roles/mariadb/templates/60-nexicloud.cnf.j2` |
| **32-1-c** Rétablissement | Rétablir la disponibilité et l'accès aux données en cas d'incident | Sauvegardes quotidiennes des CT, dump quotidien, **binlogs archivés toutes les 15 min** (RPO de 15 min, restauration à un instant précis) | `infra/proxmox/setup_backup.sh`, `infra/proxmox/files/backup/nexicloud-backup.sh`, `infra/proxmox/files/backup/nexicloud-backup-binlogs.timer` |
| **32-1-d** Tests réguliers | Tester l'efficacité des mesures | Test de restauration automatisé (dump puis rejeu des binlogs, comparé à la production), tests de sécurité (TLS, anti-DDoS, filtrage), non-régression complète | `tests/phase-09.sh`, `tests/phase-10.sh`, `tests/run_all.sh` |
| 32-1-d | | Audit de sécurité rejouable (`lynis`, fichiers en écriture à tous) | `ansible/playbooks/audit.yml` |
| **33** Notification des violations (72 h) | Détecter et documenter une violation | Supervision et alertes : service arrêté, sonde HTTP en échec, réplication, sauvegardes en retard, RAM | `ansible/roles/monitoring/templates/nexicloud.rules.yml.j2`, `ansible/roles/monitoring/templates/alertmanager.yml.j2` |
| 33 | | Journaux conservés 6 mois sur chaque CT : accès HAProxy (IP réelle du client), SSH en `VERBOSE` (clé utilisée), bannissements fail2ban | `ansible/roles/common/tasks/journald.yml`, `ansible/roles/common/templates/sshd_hardening.conf.j2` |
| 33 | | ⚠️ Journaux non centralisés, pas d'`auditd` (audit A10) : un attaquant root sur un CT peut effacer ses traces | — |
| **34** Communication aux personnes | Évaluer l'impact d'une violation | Le plan d'adressage et le schéma d'architecture permettent de délimiter rapidement le périmètre touché | `docs/ip-plan.md`, `docs/architecture.md` |

## Droits des personnes (articles 15 à 22) et sauvegardes

L'accès, la rectification, l'effacement et la portabilité se traitent dans l'administration WooCommerce, qui dispose d'outils d'export et d'effacement des données personnelles. Une donnée effacée en production **reste dans les sauvegardes jusqu'à leur expiration** : 7 jours pour les dumps et les `vzdump`, 8 jours pour les binlogs. Cette durée courte et bornée doit être mentionnée dans la politique de confidentialité. Après une restauration, il faut rejouer les demandes d'effacement reçues depuis la date de la sauvegarde.

## Procédure en cas de violation de données (article 33)

1. **Détecter et contenir** : alerte Alertmanager ou signalement. Isoler le CT concerné (`pct stop`, ou règle `firewall`) et conserver ses preuves : snapshot (`pct snapshot`) avant toute correction, puis export des journaux (`journalctl`).
2. **Qualifier** : données touchées (base `wordpress`, uploads ?), nombre de personnes, période. S'appuyer sur `docs/ip-plan.md`, `docs/architecture.md` et les journaux HAProxy et SSH.
3. **Notifier la CNIL sous 72 h** (responsable de traitement : NexiCloud, alerté par ArchiSIO « dans les meilleurs délais », article 33-2), puis les personnes si le risque est élevé (article 34).
4. **Rétablir** depuis une sauvegarde saine (`docs/runbooks/sauvegarde-restauration.md`), corriger la faille et documenter l'incident (registre des violations, article 33-5).

## Points à traiter avant la production

| # | Point | Référence |
|---|---|---|
| 1 | Chiffrement au repos des bases et des sauvegardes (PBS avec chiffrement côté client, copie hors site) | Audit A11 |
| 2 | Centralisation des journaux et `auditd` (preuves en cas de violation) | Audit A10 |
| 3 | TLS entre HAProxy et les frontaux si l'infrastructure devient multi-nodes | Audit A8 |
| 4 | Analyse d'impact (AIPD, article 35) si le volume de clients ou le profilage le justifie | DPO NexiCloud |
| 5 | Contrat de sous-traitance (article 28) entre NexiCloud et ArchiSIO, qui reprend ces mesures | Direction |
