# Runbook : staging et CI/CD

## Vue d'ensemble

```
dev ──push develop──► Gitea (git-01) ──job──► runner ci-01 (mode host)
                                                  │ lint : php -l, hadolint
                                                  │ build : tar du dépôt ──ssh──► staging-01 : docker build (image app = base + code)
                                                  │ deploy-staging ──ssh──► staging-01 : compose up (APP_IMAGE=<sha>)
                                                  │ smoke-test : commit déployé + page staging + bannière
    lancement manuel sur main (Gitea : Actions → pipeline → Run workflow)
                                                  │ deploy-prod ──ssh──► ansible-01 : ansible-playbook shop_code.yml -e shop_code_ref=<sha>
```

| Élément | Où |
|---|---|
| Pipeline | `.gitea/workflows/pipeline.yml` dans `nexicloud/shop-theme-plugins`. **Source de vérité** : `ansible/roles/gitea/files/seed/shop-theme-plugins/`, synchronisé par `playbooks/ci.yml` |
| Pile de staging | `docker/boutique/` (compose : nginx, php-fpm maison, mariadb), déployée dans `/opt/boutique` par le rôle `staging_boutique` |
| Image de base | `nexicloud/boutique-base:7.1.2` (PHP 8.4, WordPress, WooCommerce : mêmes versions que la production), construite sur `staging-01` |
| Image applicative | `nexicloud/boutique-app:<sha>` = base + `plugins/` du dépôt, construite par la CI |
| Runner | `gitea-runner` 3.5.0 sur `ci-01`, label `nexicloud` (mode host : pas de Docker sur `ci-01`) |
| Accès au staging | `https://staging.nexicloud.sio/`, réservé au réseau maison et au réseau interne (403 sinon) |
| Tests | `tests/phase-07.sh` (commit de test sur `develop`, attente de la bannière sur le staging) |

## Sécurité : passerelles à commande forcée

La clé SSH du runner n'ouvre **aucun shell** :

| Cible | Compte | Commandes acceptées |
|---|---|---|
| `staging-01` | `deploy` | `build <sha>` (contexte tar sur stdin), `deploy <sha>`, `status` (`/opt/boutique/ci-gateway.sh`) |
| `ansible-01` | `cideploy` | `deploy-prod <sha 40 caractères>` → `sudo -u nexiadmin ci-deploy-prod` (seule règle sudo) |

Toute autre commande, tout enchaînement (`;`) et toute référence mal formée sont refusés (vérifié par `tests/phase-07.sh`). La production ne reçoit le code qu'à partir de `main`, via Ansible, avec la clé de déploiement **en lecture seule** d'`ansible-01` sur le dépôt.

## Opérations courantes

```bash
# Image déployée sur le staging
pct exec 133 -- cat /opt/boutique/app.env
# Revenir à une image précédente sur le staging
pct exec 133 -- bash -c 'cd /opt/boutique && docker images nexicloud/boutique-app'
pct exec 133 -- bash -c 'cd /opt/boutique && echo APP_IMAGE=nexicloud/boutique-app:<sha> > app.env && ./compose.sh up -d --wait'
# Logs du runner
pct exec 132 -- journalctl -u gitea-runner -n 50 --no-pager
# Déployer la production sans Gitea (même chemin que la CI)
infra/proxmox/ansible.sh ansible-playbook playbooks/shop_code.yml -e shop_code_ref=main
# Place disque des images (le thin pool est surveillé)
pct exec 133 -- docker image prune -f --filter "until=168h"
```

## Pièges rencontrés

- Deux commits rapprochés : le déploiement d'un run peut s'intercaler entre le `deploy-staging` et le `smoke-test` d'un autre. C'est corrigé par `concurrency` (un run à la fois).
- `lookup('file')` retire le saut de ligne final : sans `rstrip=false`, la synchronisation voyait toujours une différence et recommitait à chaque exécution.
