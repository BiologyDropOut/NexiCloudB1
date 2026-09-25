# shop-theme-plugins

Code spécifique de la boutique NexiCloud (thème enfant, plugins maison).

| Branche | Déployée sur |
|---|---|
| `main` | production (`boutique.nexicloud.sio`), déploiement manuel via Ansible |
| `develop` | staging (`staging.nexicloud.sio`), déploiement automatique par la CI |

Workflow : branche de fonctionnalité → merge request vers `develop` → validation sur le staging → merge vers `main`.
