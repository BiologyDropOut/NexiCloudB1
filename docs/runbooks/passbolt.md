# Runbook : coffre de mots de passe Passbolt (phase 13)

## Rôle

Passbolt CE est le coffre où sont rangés **tous les secrets du PoC** : les variables du vault Ansible, le token API Proxmox, la clé privée de la CA interne et le mot de passe du vault lui-même. Le vault Ansible reste la **source de vérité** utilisée par l'automatisation. Passbolt en est la copie consultable par les humains, chiffrée de bout en bout (OpenPGP).

| Élément | Valeur |
|---|---|
| CT | `passbolt-01`, CTID 103, `10.10.10.103`, 2 vCPU, 1,5 Go, Docker (`nesting=1,keyctl=1`) |
| URL | `https://passbolt.nexicloud.sio` (HAProxy, réseau maison et réseau interne uniquement, 403 ailleurs) |
| Logiciel | `passbolt/passbolt:5.18.0-3-ce-non-root` et `mariadb:11.8`, épinglés par digest |
| Code | rôle `ansible/roles/passbolt`, playbooks `passbolt.yml`, `passbolt_accounts.yml`, `passbolt_sync.yml`, variables `ansible/group_vars/all/passbolt.yml` |
| Test | `tests/phase-13.sh` |

## Comptes

| Compte | Rôle | Clé privée | Usage |
|---|---|---|---|
| `nouvelle.adresse@exemple2.com` (variable `passbolt_admin`, depuis le 2026-12-09) | admin | dans l'extension du navigateur de l'administrateur (jamais sur le serveur) | humain : consultation, administration |
| `cypadmin@nexicloud.sio` (variable `passbolt_extra_users`, depuis le 2026-12-11) | user, **lecture** sur tous les secrets | dans l'extension du navigateur du développeur | développeur : consultation. Également administrateur WordPress (`cypadmin`) de la boutique et du staging (`group_vars/all/wordpress.yml`) |
| `ansible@nexicloud.sio` | user (moindre privilège) | `/home/nexiadmin/.passbolt/ansible.key.asc` sur `ansible-01` (0600). Phrase de passe : `vault_passbolt_bot_passphrase` | automatisation : import et mise à jour des secrets |

Il n'y a pas de serveur SMTP dans le PoC. Les liens d'inscription et de récupération sont donc remis directement : `passbolt_accounts.yml` affiche le lien tant que l'inscription n'est pas terminée.

### Première connexion de l'administrateur

1. Importer la CA interne `ansible/pki/nexicloud-ca.pem` dans le navigateur (voir [https](https.md)).
2. Installer l'**extension Passbolt** du navigateur (Firefox, Chrome ou Edge).
3. Depuis le réseau maison, ouvrir le lien affiché par :
   ```bash
   infra/proxmox/ansible.sh ansible-playbook playbooks/passbolt_accounts.yml
   ```
4. Choisir une **phrase de passe forte** et **télécharger le kit de récupération** (clé privée). Le conserver hors du PoC : sans lui, on ne peut pas récupérer le compte.
5. Relancer `passbolt_sync.yml` : les secrets sont alors partagés avec l'administrateur en tant que propriétaire.

### Autres comptes (développeurs)

Ajouter une entrée à `passbolt_extra_users` (`permission` : 1 lecture, 7 modification, 15 propriétaire), lancer `passbolt_accounts.yml` et remettre le lien d'inscription affiché à la personne. Une fois son inscription terminée (sa clé publique est nécessaire), `passbolt_sync.yml` lui partage le dossier et chaque secret.

## Import et mise à jour des secrets

```bash
infra/proxmox/ansible.sh ansible-playbook playbooks/passbolt_sync.yml
```

- Toutes les variables `vault_*` arrivent dans le dossier « NexiCloud PoC », avec un nom lisible, leur compte et leur URL (`passbolt_secret_meta`). Le mot de passe du vault y est ajouté. Un dictionnaire, comme les sels WordPress, est stocké en JSON.
- Le playbook est idempotent. Il crée les secrets absents et met à jour ceux dont la valeur du vault a changé. Il partage le dossier et chaque secret avec l'administrateur dès que son inscription est terminée.
- Une nouvelle variable du vault est importée automatiquement. Pour lui donner un nom lisible, il suffit d'ajouter une entrée dans `passbolt_secret_meta`.

### Rotation d'un secret

1. Changer la valeur dans le vault : `ansible-vault edit ansible/group_vars/all/vault.yml`, depuis la racine du dépôt.
2. Appliquer le playbook du service concerné, par exemple `playbooks/monitoring.yml` pour Grafana.
3. Lancer `passbolt_sync.yml` : le secret est mis à jour dans Passbolt, et l'historique est conservé côté serveur.

## Sécurité

- **Chiffrement de bout en bout.** Chaque secret est chiffré pour la clé publique de chaque utilisateur qui y a accès, et le serveur ne voit jamais les secrets en clair.
- **Réseau.** Le TLS est terminé par HAProxy, avec un certificat de la CA interne et HSTS, et `PASSBOLT_SSL_FORCE` est actif. Seuls les load-balancers sont reconnus comme proxys de confiance. Le pare-feu (hook forward) réserve le port 8080 aux load-balancers.
- **Inscription publique fermée.** Seul un administrateur peut créer des comptes.
- **Clés.** Les clés JWT sont en lecture seule (`root:www-data`, 0550/0440). La clé serveur OpenPGP porte l'identité `passbolt@nexicloud.sio`.
- **Ligne de commande.** Le compte technique passe les valeurs à `go-passbolt-cli` en arguments, donc elles sont visibles quelques instants dans la liste des processus. Cela ne concerne que `ansible-01`, un CT dédié à l'administration. Toutes les tâches sont en `no_log`.

## Sauvegarde et restauration

| Quoi | Quand | Où | Rétention |
|---|---|---|---|
| Dump MariaDB + clés serveur (`/etc/passbolt/gpg`) | 00:40 (`passbolt-backup.timer`) | `passbolt-01:/var/backups/passbolt/<date>/` | 7 jours |
| CT complet (`vzdump`, job `nexicloud-critical`) | 01:00 | `/mnt/pve-backup/dump` | 7 jours |

Restauration de la base, depuis `passbolt-01` :

```bash
cd /opt/passbolt
d=/var/backups/passbolt/<date>
./passbolt.sh compose stop passbolt
gunzip -c "$d/passbolt.sql.gz" | ./passbolt.sh compose exec -T db sh -c 'mariadb -u passbolt -p"$MARIADB_PASSWORD" passbolt'
# Server keys (only if the gpg volume is lost):
gunzip -c "$d/gpg.tar.gz" | ./passbolt.sh compose exec -T -u 0 passbolt tar -C /etc/passbolt -xf -
./passbolt.sh compose start passbolt
./passbolt.sh cake passbolt healthcheck
```

Restauration complète : `pct restore` de la dernière archive `vzdump-lxc-103-*` (voir [sauvegarde-restauration](sauvegarde-restauration.md)).

## Exploitation

```bash
pct exec 103 -- /opt/passbolt/passbolt.sh compose ps
pct exec 103 -- /opt/passbolt/passbolt.sh cake passbolt healthcheck
pct exec 103 -- /opt/passbolt/passbolt.sh sql "SELECT username, active FROM users"
pct exec 103 -- systemctl start passbolt-backup.service   # sauvegarde immédiate
```

## Dépannage

| Symptôme | Cause probable | Action |
|---|---|---|
| 403 sur `passbolt.nexicloud.sio` | accès hors du réseau maison ou du réseau interne | se connecter depuis le LAN |
| Healthcheck `[FAIL] SSL force` ou HAProxy DOWN (302) | sonde sans `X-Forwarded-Proto: https` | voir `haproxy.cfg.j2`, backends restreints |
| `go-passbolt-cli` : « key can not be used to encrypt » | clé sans sous-clé de chiffrement | la clé est générée par `passbolt_accounts.yml` (`sign,cert` + sous-clé `encr`) |
| Lien d'inscription expiré | jeton `register` désactivé | `./passbolt.sh cake passbolt recover_user -u <email>`, puis remettre le nouveau lien |
| Administrateur bloqué (phrase de passe perdue ou mal tapée à l'inscription) | La clé privée, y compris celle du kit de récupération, est chiffrée par cette phrase. Passbolt CE n'a pas de récupération par un administrateur | Recréer le compte (voir ci-dessous). Aucun secret n'est perdu : le compte technique en est copropriétaire |

### Recréer le compte de l'administrateur

Cette procédure a été utilisée le 2026-11-29, après une phrase de passe mal tapée à l'inscription.

```bash
# 1. Technical account temporarily admin (the CLI impersonates an existing admin)
pct exec 103 -- /opt/passbolt/passbolt.sh cake passbolt user_promote_to_administrator -q \
  -a nouvelle.adresse@exemple2.com -u ansible@nexicloud.sio
# 2. It deletes the locked account (go-passbolt-cli on ansible-01)
passbolt delete user --id <id from: ./passbolt.sh sql "SELECT id, username FROM users">
# 3. Re-registration + technical account back to "user" (enforced by the playbook)
infra/proxmox/ansible.sh ansible-playbook playbooks/passbolt_accounts.yml   # prints the new link
# 4. After the registration in the browser: share the secrets again
infra/proxmox/ansible.sh ansible-playbook playbooks/passbolt_sync.yml
```
