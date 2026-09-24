# Runbook : Ansible (`ansible-01`, CTID 102)

| Élément | Valeur |
|---|---|
| Contrôleur | `ansible-01` (10.10.10.102) : ansible-core 2.19, ansible-lint 25.2 |
| Code | Le repo est monté **en lecture seule** sur `/opt/nexicloud` (bind mount du host). Les modifications se font sur le host, puis sont commitées et poussées |
| Compte | `nexiadmin` : clé ed25519 générée dans le CT (la clé privée ne sort jamais du CT), sudo sans mot de passe |
| Lancement depuis le host | `infra/proxmox/ansible.sh <commande>`, par exemple `infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml` |
| Création ou reconstruction | `infra/proxmox/bootstrap_ansible.sh` (idempotent) |

Le wrapper `ansible.sh` est nécessaire, car ansible-core 2.19 refuse les descripteurs non bloquants fournis par `pct exec` et exige une locale UTF-8.

## Ajouter un nouveau CT à la gestion Ansible

1. `infra/proxmox/create_ct.sh <ctid> <hostname> <ram> <disk>`. Il injecte pour root les clés de `infra/proxmox/files/authorized_keys` (host et contrôleur), et le résolveur est dns-01.
2. Ajouter l'hôte dans son groupe de `ansible/inventory/hosts.yml` (`ansible_host: 10.10.10.<ctid>`).
3. Lancer le bootstrap, en root et une seule fois : `infra/proxmox/ansible.sh ansible-playbook playbooks/bootstrap.yml --limit <hostname>`.
4. Appliquer la base : `infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml --limit <hostname>`. Après cela, **root ne peut plus se connecter en SSH**.

## Rôle `common`

Mises à jour (`apt upgrade safe`), paquets de base, compte `nexiadmin`, fuseau `Europe/Paris`, locales, résolveur, durcissement SSH (pas de root, clé uniquement, `MaxAuthTries 3`), `unattended-upgrades`, et masquage de `tmp.mount` (sinon le `/tmp` en tmpfs de Debian 13 est compté dans la RAM du CT).

**NTP** : un CT LXC ne peut pas régler l'horloge. Tous utilisent celle du host, synchronisée par chrony avec `makestep 1 -1` (`infra/proxmox/setup_time.sh`), car le node est une VM VirtualBox qui peut prendre plusieurs minutes de retard après une mise en veille.

## Secrets (ansible-vault)

- Fichier chiffré : `ansible/group_vars/all/vault.yml` (variables `vault_*`).
- Mot de passe : `/root/.config/nexicloud/vault_pass` sur le host (lien `/root/.vault_pass`) et `~/.vault_pass` sur `ansible-01`. Il n'est jamais dans Git. **Le sauvegarder hors du node** : sans lui, le vault est illisible.
- Modifier, depuis le host : `cd ansible && ansible-vault edit group_vars/all/vault.yml`, puis commit.

## Accès de secours

Si SSH est cassé (clé perdue, sshd mal configuré), passer par le host : `pct enter <ctid>`, ou `pct exec <ctid> -- <commande>`.

## Snapshots

`pct snapshot 102` est **impossible** : Proxmox refuse les snapshots d'un CT qui a un bind mount. `ansible-01` ne contient aucune donnée propre (le code est sur le host et sur GitHub) : on le reconstruit avec `bootstrap_ansible.sh`, et il est couvert par les sauvegardes `vzdump` de la phase 9, qui ignorent le bind mount.
