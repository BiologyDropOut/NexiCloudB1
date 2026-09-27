# Runbook : Git interne (Gitea, `git-01`, CTID 131)

| Élément | Valeur |
|---|---|
| Web | `https://git.nexicloud.sio/`, via HAProxy (VIP, en-tête `Host`), depuis le PoC et depuis la maison |
| SSH Git | `ssh://git@git.nexicloud.sio:31913/<org>/<repo>.git` : host `:31913` → VIP `:31913` (HAProxy en mode TCP) → serveur SSH intégré de Gitea (`git-01:2222`). URL identique partout |
| Admin | `giteaadmin`, mot de passe `vault_gitea_admin_password` |
| Données | `/var/lib/gitea` (SQLite + dépôts) : à sauvegarder (phase 9) |
| Config | Rôle `gitea` (`/etc/gitea/app.ini` en lecture seule pour Gitea, secrets dans le vault) |
| Choix | `docs/choix-serveur-git.md` |

L'administration de `git-01` (SSH port 22, `nexiadmin`) est séparée de l'accès Git (port 2222, utilisateur `git` géré par Gitea).

## Dépôts

| Dépôt | Rôle |
|---|---|
| `nexicloud/shop-theme-plugins` | Code spécifique de la boutique : `main` = production, `develop` = staging |
| `smoketest/probe` | Réservé à `tests/phase-06.sh` (un commit par exécution) |

## Opérations courantes

```bash
# Ajouter un utilisateur (les inscriptions sont fermées)
pct exec 131 -- su git -c "gitea --config /etc/gitea/app.ini --work-path /var/lib/gitea admin user create --username <nom> --email <mail> --random-password"
# Santé
curl -s -H 'Host: git.nexicloud.sio' http://10.10.10.110/api/healthz
# Logs
pct exec 131 -- journalctl -u gitea -n 50 --no-pager
```

## Mise à jour de Gitea

Changer `gitea_version` et `gitea_sha256` dans `roles/gitea/defaults/main.yml` (empreinte : `https://dl.gitea.com/gitea/<v>/gitea-<v>-linux-amd64.sha256`), puis lancer `infra/proxmox/ansible.sh ansible-playbook playbooks/git.yml`. L'ancien binaire reste disponible (`/usr/local/bin/gitea-<ancienne>`) : pour revenir en arrière, il suffit de remettre l'ancienne version.
