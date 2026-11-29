# Audit de sécurité du PoC (tâche 10.4)

Date : 2026-09-27. Rejouable avec `tests/phase-10.sh` (section 10.4) et `ansible-playbook playbooks/audit.yml`. Les preuves brutes sont dans [`docs/audit/`](audit/).

## Méthode

| Contrôle | Outil | Détail |
|---|---|---|
| Exposition externe | `nmap -sS -p-` (TCP, 65 535 ports) et `nmap -sU --top-ports 30` | Cible `192.168.1.222`, depuis `test-01`. Ses paquets traversent la même chaîne DNAT (`ip portfw`) que ceux du réseau maison : le scan voit les services du host et toutes les redirections, comme un poste du LAN. |
| Exposition interne | `nmap -sS -p-` | Tout `10.10.10.0/24` (host et 17 CT), depuis `test-01` : c'est la vue d'un attaquant qui aurait compromis un CT. |
| Configuration système | `lynis audit system` (3.1, profil par défaut) | Sur les 17 CT, via `playbooks/audit.yml`. |
| Permissions | `find -perm -0002` | Fichiers accessibles en écriture à tous, et répertoires sans *sticky bit*, sur les 17 CT. |

Critères de classement :
- **Critique** : un attaquant (Internet, ou un CT compromis) peut atteindre des données sensibles ou neutraliser la détection. Correction immédiate obligatoire.
- **Avertissement** : risque réel mais limité ou conditionnel. Correction planifiée.
- **Info** : écart aux bonnes pratiques sans risque significatif dans le contexte du PoC, ou non applicable (LXC).

## Synthèse

| Niveau | Nombre | Corrigés | Restants |
|---|---|---|---|
| Critique | 2 | **2** | 0 |
| Avertissement | 12 | 3 | 9 (plan ci-dessous) |
| Info | 7 | — | — |

| Indicateur | Avant | Après |
|---|---|---|
| Indice de durcissement lynis (min–max sur 17 CT) | 66–68 | **69–71** |
| Avertissements lynis | 33 (2 types) | 16 (1 type : résolveur DNS unique) |
| Ports internes sensibles joignables depuis un CT quelconque | 9 (supervision, MariaDB, Gitea) | **0** |
| Fichiers accessibles en écriture à tous | 0 | 0 |

## Critique

### C1. Supervision ouverte à tout le réseau interne ✅ corrigé

- **Constat** (`audit/nmap-internal.txt`) : sur `monitor-01`, Prometheus (9090, avec `--web.enable-lifecycle`), Alertmanager (9093, plus 9094, le port de cluster *gossip*), blackbox (9115) et Grafana (3000) acceptaient les connexions de **n'importe quel CT**, sans authentification, sauf pour Grafana.
- **Risque** : un attaquant qui compromet le CT le plus exposé (un frontal WordPress) peut **créer un « silence » dans Alertmanager** et agir sans déclencher d'alerte. Il peut aussi arrêter Prometheus (`POST /-/quit`), cartographier toute l'infrastructure par les métriques, et contourner la restriction d'IP de Grafana appliquée par HAProxy en l'attaquant directement sur le port 3000.
- **Correction** : nouveau rôle Ansible `firewall` (table nftables dédiée `inet nexicloud_fw`, politique `drop` en entrée). Sur `monitor-01` (`group_vars/monitoring.yml`) :
  - Grafana n'est accessible que depuis les load-balancers ;
  - les API de Prometheus et d'Alertmanager ne le sont que depuis le host (tests) ;
  - blackbox n'est accessible qu'en local.

  Le port de cluster d'Alertmanager est fermé (`--cluster.listen-address=`, instance unique).
- **Vérification** : `audit/nmap-internal-after.txt` montre qu'aucun port n'est plus ouvert depuis `test-01` sur les 4 CT protégés. Le test 10.4 vérifie ces ports un par un, ainsi que les flux légitimes. Les tests de la phase 8 (alerte en moins de 2 min) restent verts.

### C2. MariaDB joignable depuis tous les CT ✅ corrigé

- **Constat** : le port 3306 des deux bases était joignable depuis les 17 CT. Les comptes `wordpress` (tous les droits sur la base de la boutique) et `repl` sont autorisés depuis `10.10.10.%`.
- **Risque** : les données de vente sont des **données personnelles** (RGPD, article 32). N'importe quel CT (staging, qui exécute le code poussé en CI, runner CI, CT de test) pouvait tenter une attaque par force brute ou exploiter une faille de MariaDB.
- **Correction** : rôle `firewall` sur `shop_db` (`group_vars/shop_db.yml`). Le port 3306 n'est ouvert qu'aux deux frontaux et à l'autre base (réplication), et le port 9104 (mysqld_exporter) qu'à la supervision. Même traitement pour `git-01` (avertissement A3).
- **Vérification** : 3306 filtré depuis `test-01`, ouvert depuis `shop-web-01` et depuis l'esclave. Réplication `Yes/Yes`, tests des phases 5 et 9 (restauration) verts.

## Avertissement

| # | Constat | Risque | Action |
|---|---|---|---|
| A1 | SSH des CT : `AllowTcpForwarding` et `AllowAgentForwarding` à `yes`, `LogLevel INFO` (lynis SSH-7408) | Pivot à travers un compte SSH compromis, et pas de trace de la clé utilisée | ✅ **Corrigé** (rôle `common`) : redirections désactivées, `LogLevel VERBOSE`. Les autres suggestions (`MaxSessions 2`, port non standard) sont écartées : elles gêneraient Ansible (sessions multiplexées) sans gain réel, puisque l'authentification est déjà par clé uniquement et le compte root interdit |
| A2 | Bannière SMTP de Postfix révélant le logiciel (lynis MAIL-8818, 17 CT) | Divulgation d'information. Faible, car Postfix n'écoute qu'en local | ✅ **Corrigé** (rôle `common`) : `smtpd_banner = $myhostname ESMTP` |
| A3 | Gitea joignable en direct (3000, 2222) depuis tous les CT | Contournement de HAProxy : ni TLS, ni limitation de débit, ni fail2ban | ✅ **Corrigé** (rôle `firewall` sur `git-01`) : ports réservés aux load-balancers, plus le host pour le test SSH direct |
| A4 | Host : **`rpcbind` (111 TCP/UDP) exposé sur le réseau maison** (`audit/nmap-host*.txt`) | Divulgation des services RPC, et vecteur connu d'amplification UDP (DDoS par réflexion). Aucun stockage NFS n'est configuré, donc ce service est inutile | **Soumis à validation** (host, `CLAUDE.md`) : désactiver `rpcbind.service` et `rpcbind.socket` sur le host. À défaut, filtrer 111 depuis `vmbr0` |
| A5 | Host : interface Proxmox (8006), SSH (22) et `spiceproxy` (3128) ouverts à tout le réseau maison | Surface d'administration exposée. Les mots de passe restent le seul rempart pour l'interface web | Restreindre au poste d'administration ou à Tailscale (déjà présent), via le pare-feu Proxmox. Modification du host : soumise à validation |
| A6 | Redirection 24132 vers le SSH de `test-01` (preuve de la tâche 1.4) | `test-01` contient les outils d'attaque (`siege`, `nmap`) et est exposé au LAN | Retirer la redirection en production (test 1.4 à adapter). Conservée dans le PoC, où elle sert de critère d'acceptation |
| A7 | Un seul résolveur DNS pour tous les CT (lynis NETW-2705) | Disponibilité : la panne de `dns-01` empêche la résolution interne | Ajouter `dns-02` (même rôle `unbound`) et le déclarer dans `common_dns_servers` |
| A8 | Trafic HAProxy vers les backends en clair (HTTP sur `vmbr1`) | Les données de la boutique, dont les informations clients, circulent en clair sur le bridge interne | Acceptable sur un node unique (bridge sans port physique). En production multi-nodes : TLS de HAProxy vers les frontaux (`ssl verify required ca-file`) ou réseau chiffré |
| A9 | Exporters (9100, 8405) et backends Nginx (80) joignables depuis tous les CT | Cartographie de l'infrastructure, contournement de HAProxy pour le site statique | Étendre le rôle `firewall` à tous les CT (micro-segmentation complète), après avoir recensé les flux des tests |
| A10 | Pas de journalisation centralisée ni d'audit système (lynis LOGG-2154, ACCT-9628) | Traces perdues si un CT est compromis ou détruit, pas de preuve pour la notification RGPD (article 33) | Centraliser les journaux (Loki ou `systemd-journal-remote` sur `monitor-01`) et activer `auditd` sur les CT sensibles |
| A11 | Sauvegardes non chiffrées et non externalisées | Voir `docs/runbooks/sauvegarde-restauration.md` | Proxmox Backup Server hors site, avec chiffrement côté client |
| A12 | **Résolveur DNS récursif exposé au réseau maison** (`192.168.1.222:53` TCP/UDP → `dns-01`, vue « home », écart validé à la tâche 2.1). **Conservé à la demande du client** (2026-09-28) | Déjà limité par `access-control` (seuls `192.168.1.0/24`, le réseau interne et localhost sont servis, `refuse` pour le reste) et par une vue qui ne publie que les noms des services. Risques restants : réflexion et amplification DNS depuis le LAN (aucune limite de débit), résolutions transmises en clair aux résolveurs publics (pas de DNS-over-TLS), un seul serveur (A7) | **Point d'amélioration de l'infrastructure**, sans suppression du service : 1) limiter le débit par client (`ip-ratelimit`, `ratelimit`) et refuser les requêtes `ANY` (`deny-any: yes`) ; 2) chiffrer le transfert vers l'amont (`forward-tls-upstream: yes`, résolveurs DoT) ; 3) vérifier que la validation DNSSEC est active (ancre de confiance de Debian) et la tester dans `tests/phase-02.sh` ; 4) second résolveur (A7) ; 5) superviser le volume de requêtes (exporter Unbound dans Prometheus) |

## Info

| # | Constat | Commentaire |
|---|---|---|
| I1 | Aucun fichier accessible en écriture à tous, aucun répertoire en écriture à tous sans *sticky bit* (17 CT) | Conforme |
| I6 | Couches d'images Docker (`/var/lib/docker`) exclues du contrôle I1 (décision du client, 2026-11-29) : l'image officielle Passbolt livre 12 fichiers en 0666 (configurations supervisor, PHP-FPM, scripts d'entrée) | Contenu amont, non modifiable proprement. Risque résiduel limité au conteneur : il tourne en non-root (`www-data`), et une modification ne touche que sa couche d'écriture, perdue à la recréation. À surveiller lors des mises à jour de l'image (version épinglée par digest) |
| I2 | Durcissement noyau (lynis KRNL-6000 : `send_redirects`, `accept_redirects`…) | En LXC, le noyau est partagé avec le host : ces réglages se font sur le host, pas dans les CT |
| I3 | Partitions séparées pour `/var`, `/tmp` et `/home` (FILE-6310), pilotes USB et firewire (USB-1000, STRG-1846), `/vmlinuz` absent (KRNL-5788) | Sans objet dans un conteneur LXC |
| I4 | Politique de mots de passe (AUTH-9262, AUTH-9286) | Aucun compte n'utilise de mot de passe : SSH par clé uniquement, root interdit |
| I5 | Outils suggérés : `debsums`, `apt-show-versions`, AIDE, antimalware (PKGS-7370, FINT-4350, HRDN-7230) | À évaluer pour la production (AIDE sur les frontaux WordPress en priorité) |
| I6 | Bannières légales (BANN-7126, BANN-7130) | À ajouter si la politique de l'entreprise l'exige |
| I7 | lynis signale l'absence de HTTPS sur Nginx (HTTP-6710, frontaux et backends) | Voulu : le TLS est terminé sur HAProxy (tâche 10.1). Voir A8 |

## Plan de remédiation

| Priorité | Action | Qui / quand |
|---|---|---|
| 1 | A4 : désactiver `rpcbind` sur le host | Validation humaine requise, puis immédiat |
| 2 | A5 : restreindre 8006, 22 et 3128 du host au poste d'administration ou à Tailscale | Validation humaine, avant toute mise en production |
| 3 | A9 : micro-segmentation de tous les CT avec le rôle `firewall` | Phase suivante (après recensement des flux) |
| 4 | A10 : journalisation centralisée et `auditd` | Avant la production (RGPD, article 33) |
| 5 | A7 et A12 : second résolveur DNS, puis durcissement du résolveur récursif conservé (limitation de débit, `deny-any`, DNS-over-TLS vers l'amont, DNSSEC testé) | Avant la production |
| 6 | A6, A8, A11 | Architecture de production (multi-nodes, PBS hors site) |

Le rapport a été relancé après correction (`docs/audit/lynis-apres.csv`, `docs/audit/nmap-internal-after.txt`). Le test `tests/phase-10.sh` vérifie à chaque exécution que les corrections sont en place, et que l'exposition externe correspond exactement à la liste documentée ici.
