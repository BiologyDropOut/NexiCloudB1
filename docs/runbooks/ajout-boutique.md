# Runbook : ajout d'une micro-boutique

NexiCloud vend des micro-boutiques WooCommerce. Ce runbook décrit comment ajouter une boutique, par exemple `mode.nexicloud.sio`, à côté de la boutique de démonstration `boutique.nexicloud.sio`.

> **État dans le PoC** : l'infrastructure partagée (frontaux, bases, load-balancers, CA, sauvegardes, supervision) est prête pour plusieurs boutiques. En revanche, le rôle `shop_web` n'installe encore **qu'un seul site** : ses variables (`shop_web_root`, `shop_web_url`, `shop_web_db_*`) décrivent une boutique, et le vhost Nginx porte un nom fixe. La section 1 décrit le seul changement de code à faire une fois. La section 2 est la procédure à suivre pour chaque nouvelle boutique.

## Principe retenu : une instance WordPress par boutique, sur les frontaux partagés

| Choix | Pourquoi |
|---|---|
| Une instance WordPress et **une base par boutique** (`shop_<nom>`), sur le cluster MariaDB existant | Isolation des données de chaque client (RGPD : un export, un effacement ou une restauration ne touche qu'une boutique), et mises à jour de plugins indépendantes |
| Les mêmes frontaux `shop-web-01/02`, un vhost Nginx et un pool PHP-FPM par boutique | Aucun CT de plus (RAM limitée). Chaque pool tourne avec son propre utilisateur Unix, ce qui empêche une boutique compromise de lire les fichiers d'une autre |
| Plutôt que WordPress Multisite | Multisite partage une base et des plugins : une faille ou une mise à jour concerne toutes les boutiques d'un coup |
| Routage par nom d'hôte dans HAProxy, sessions sticky, un nom de plus dans le certificat | Aucun nouveau port exposé, même TLS et même protection anti-DDoS pour toutes les boutiques |

## 1. Une seule fois : rendre `shop_web` multi-boutiques

1. Remplacer les variables d'une boutique par une liste, dans `ansible/group_vars/shop_web.yml` :
   ```yaml
   shop_web_shops:
     - name: boutique            # identifiant : répertoire, base, pool, vhost
       host: boutique.nexicloud.sio
       title: Boutique NexiCloud
       db_password: "{{ vault_wp_db_password }}"
       salts: "{{ vault_wp_salts }}"
     - name: mode
       host: mode.nexicloud.sio
       title: Mode NexiCloud
       db_password: "{{ vault_shop_mode_db_password }}"
       salts: "{{ vault_shop_mode_salts }}"
   ```
2. Dans `roles/shop_web`, boucler sur `shop_web_shops` (`loop` ou `include_tasks` par boutique) pour : `code.yml` (arborescence `/var/www/<name>`), `wp-config.php.j2`, `boutique.conf.j2` (renommé `shop.conf.j2`, `server_name {{ shop.host }}`), `fpm-pool.conf.j2` (un pool par boutique) et `site.yml` (`wp core install`, `run_once`).
3. Dans `roles/mariadb/tasks/master.yml`, créer une base et un compte par boutique, avec des droits limités à sa base.
4. Uploads : un répertoire par boutique, `/srv/nexicloud/shop-uploads/<name>`, dans le bind mount existant (`infra/proxmox/setup_shop_storage.sh`).
5. HAProxy (`roles/haproxy`) : remplacer `haproxy_shop_host` par la liste des hôtes (`shop_web_shops | map(attribute='host')`) dans l'ACL `host_shop`. Le même backend sert toutes les boutiques.
6. Sauvegardes : `nexicloud-backup db` doit prendre toutes les bases `shop_*` et `wordpress` (`--databases`), et `tests/phase-09.sh` doit comparer chaque base.

Valider sur le staging, relancer `site.yml`, puis `make test` : la boutique existante doit rester strictement identique (`changed=0` à la 2ᵉ exécution).

## 2. Pour chaque nouvelle boutique (exemple : `mode`)

| # | Action | Fichier |
|---|---|---|
| 1 | Générer les secrets : mot de passe de la base et sels WordPress (`openssl rand -base64 48`), puis `ansible-vault edit ansible/group_vars/all/vault.yml` → `vault_shop_mode_db_password`, `vault_shop_mode_salts` | vault |
| 2 | Ajouter l'entrée `mode` à `shop_web_shops` | `ansible/group_vars/shop_web.yml` |
| 3 | DNS interne : `- {name: mode, ip: 10.10.10.110}` dans `unbound_services`, et `mode` dans les services de la vue « home » | `ansible/group_vars/dns.yml` |
| 4 | Certificat : ajouter `mode.nexicloud.sio` à `haproxy_tls_names`. La demande de certificat change, donc un nouveau certificat est émis automatiquement par la CA interne | `ansible/roles/haproxy/defaults/main.yml` |
| 5 | Supervision : ajouter `https://mode.nexicloud.sio/` à `monitoring_http_probes` | `ansible/roles/monitoring/defaults/main.yml` |
| 6 | Commiter (pre-commit : gitleaks), pousser | — |
| 7 | Appliquer : `infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml`. Rôles concernés : `unbound`, `mariadb`, `shop_web`, `haproxy`, `monitoring`. HAProxy est rechargé sans coupure, un load-balancer à la fois | — |
| 8 | Vérifier : `curl https://mode.nexicloud.sio/` → 200 (depuis `test-01`) ; certificat valide (`openssl s_client -servername mode.nexicloud.sio`) ; sonde UP dans Grafana ; `tests/phase-05.sh` et `tests/phase-10.sh` verts | — |
| 9 | Remettre au client l'URL d'administration (`/wp-admin/`) et le compte administrateur, par un canal sûr. Lui rappeler les obligations RGPD : politique de confidentialité, durées de conservation | — |

## Retirer une boutique

1. Export final (dump de sa base et archive de son répertoire d'uploads), remis au client ou conservé selon le contrat.
2. Retirer l'entrée des listes des étapes 2 à 5, puis relancer `site.yml`.
3. Supprimer la base (`DROP DATABASE shop_<nom>`) et les fichiers. ⚠️ C'est une suppression de données : validation humaine, et l'effacement doit être tracé (RGPD). Les sauvegardes qui contiennent encore la boutique expirent au bout de 7 jours (`docs/rgpd.md`).

## Capacité

Chaque boutique ajoute un pool PHP-FPM sur chacun des deux frontaux (768 Mo). Au-delà de quelques boutiques actives, augmenter la RAM des frontaux, puis ajouter un troisième frontal au groupe `shop_web` (même procédure que « Ajouter un backend » dans `corporate.md`). Surveiller la RAM des CT dans Grafana et le seuil de 15 % du node (`NodeMemoryLow`).
