# Runbook : schéma de l'infrastructure Proxmox (phase 15)

## Rôle

Une page web présente le schéma réseau du node Proxmox : réseau maison, redirections de ports du host, bridges, les 19 conteneurs LXC regroupés par zone, ainsi que les flux principaux (VIP, HAProxy, réplication MariaDB, CI). Des tableaux complètent le schéma : conteneurs avec leurs ressources, sites publiés par HAProxy, ports redirigés et stockage.

| Élément | Valeur |
|---|---|
| URL | `https://infra.nexicloud.sio` |
| Accès | réseau maison et réseau interne uniquement (403 ailleurs), puis authentification HTTP Basic |
| Identifiants | compte `RootPaul2`. Le mot de passe est dans Passbolt, dossier « NexiCloud PoC », secret « Schéma de l'infrastructure Proxmox » |
| Service | HAProxy, sur les deux load-balancers : la page est servie par `http-request return`, sans backend ni nouveau CT ni nouveau port |
| Code | `ansible/roles/haproxy/files/infra/` (`index.html`, `app.js`), template `haproxy.cfg.j2`, variables `haproxy_infra_*` |
| Test | `tests/phase-15.sh` |

## Secrets

Le mot de passe est dans `vault_infra_map_password`. `passbolt_sync.yml` l'importe dans Passbolt sous le nom « Schéma de l'infrastructure Proxmox », avec l'utilisateur et l'URL. Il a été créé selon les règles par défaut du générateur de Passbolt : 18 caractères, majuscules, minuscules, chiffres et caractères spéciaux, sans caractères ambigus.

Les load-balancers ne reçoivent que son hash SHA-512 crypt. Le rôle `haproxy` le calcule sur place (`openssl passwd -6`, sel fixe `haproxy_infra_salt`), puis le place dans la `userlist infra_users`. Le mot de passe en clair n'est jamais écrit sur les load-balancers.

**Connexion :** la fenêtre d'authentification du navigateur n'est pas remplie par l'extension Passbolt. Il faut copier l'utilisateur puis le mot de passe depuis la fiche Passbolt et les coller.

### Changer le mot de passe

```bash
ansible-vault edit ansible/group_vars/all/vault.yml   # vault_infra_map_password (générateur Passbolt)
infra/proxmox/ansible.sh ansible-playbook playbooks/corporate.yml --limit corp_lb
infra/proxmox/ansible.sh ansible-playbook playbooks/passbolt_sync.yml
```

## Mettre à jour le schéma

Les données sont dans les tableaux en tête de `app.js` (`CTS`, `VHOSTS`, `NAT`, `STO`). Après un ajout de CT dans `infra/proxmox/cts.list`, il faut aussi l'ajouter dans `CTS`, sinon `tests/phase-15.sh` échoue. Ensuite, appliquer `corporate.yml --limit corp_lb`. Le handler recharge HAProxy, ce qui est nécessaire parce que les fichiers sont lus au chargement de la configuration.

**Limite :** chaque fichier, en-têtes compris, doit tenir dans un tampon HAProxy (`tune.bufsize`, 16 Kio). Le test vérifie que chacun fait moins de 15 000 octets. Si la page grossit, il faut la découper en plusieurs fichiers.

## Dépannage

| Symptôme | Cause probable | Action |
|---|---|---|
| 403 | accès hors du réseau maison ou du réseau interne | se connecter depuis le LAN |
| 401 en boucle | mauvais mot de passe, ou HAProxy pas reconfiguré après une rotation | copier-coller depuis Passbolt. Relancer `corporate.yml --limit corp_lb` |
| Page vide ou ancienne | HAProxy pas rechargé, ou cache | `systemctl reload haproxy` sur `corp-lb-01/02`. La page est servie en `no-store` |
| HAProxy refuse la configuration | fichier trop gros pour `http-request return` | réduire ou découper le fichier |
