# Runbook : supervision (`monitor-01`, CTID 141)

| Élément | Valeur |
|---|---|
| Grafana | `https://monitor.nexicloud.sio/` via HAProxy, réservé au réseau maison et au réseau interne (403 sinon). Compte `admin`, mot de passe `vault_grafana_admin_password` |
| Tableau de bord | **NexiCloud Overview** (dossier NexiCloud), provisionné depuis `ansible/roles/grafana/files/dashboards/nexicloud-overview.json`. Il n'est pas modifiable dans l'interface : on modifie le JSON puis on relance le rôle |
| Prometheus | `http://10.10.10.141:9090` (interne), rétention 7 jours, cibles générées depuis l'inventaire Ansible |
| Alertmanager | `http://10.10.10.141:9093` (interne). Pas de serveur mail : alertes visibles dans Alertmanager et Grafana. Un récepteur (webhook, ntfy…) s'ajoute dans `roles/monitoring/templates/alertmanager.yml.j2` |
| Collecte | `node_exporter` sur chaque CT et sur le host (`10.10.10.1:9100` uniquement), exporter intégré de HAProxy (`:8405/metrics`), `mysqld_exporter` sur les deux BDD (retard de réplication), sondes HTTP blackbox (services via la VIP et chaque backend Corporate) |
| Déploiement | `infra/proxmox/ansible.sh ansible-playbook playbooks/monitoring.yml`, et `infra/proxmox/setup_host_monitoring.sh` pour le host |
| Tests | `tests/phase-08.sh` (arrête puis redémarre `corp-web-01`) |

## Alertes

| Alerte | Condition | Gravité |
|---|---|---|
| `InstanceDown` | une cible ne répond plus depuis 30 s | critical |
| `HttpProbeFailed` | une sonde HTTP échoue depuis 30 s | critical |
| `HAProxyServerDown` | un serveur est DOWN dans HAProxy depuis 30 s | warning |
| `MariaDBReplicationBroken` | thread IO ou SQL arrêté depuis 1 min | critical |
| `MariaDBReplicationLag` | retard > 5 s depuis 1 min | warning |
| `NodeMemoryLow` | RAM libre du node < 15 % depuis 5 min (**seuil d'arrêt de `CLAUDE.md`**) | critical |
| `DiskSpaceLow` | < 15 % d'espace libre depuis 10 min | warning |

Mesure : `corp-web-01` arrêté, l'alerte `InstanceDown` arrive dans Alertmanager en 58 à 60 s (critère < 2 min). Les alertes corrélées (sonde du backend, serveur DOWN vu par les deux LB) arrivent en même temps.

## Tableau de bord : choix de représentation

- Chiffres clés en tuiles (cibles DOWN, alertes, retard de réplication) et une jauge pour la RAM libre du node face au seuil de 15 %.
- Couleurs de statut (vert, orange, rouge) réservées aux seuils, toujours accompagnées de la valeur ou du libellé (UP/DOWN).
- Couleur fixe par entité : `be_corp_web` et `www` en bleu, `be_shop_web` et `boutique` en orange, `be_git` et `git` en aqua, `be_staging` et `staging` en jaune, `be_monitor` et `monitor` en magenta. La palette a été vérifiée par le validateur (daltonisme et contraste) et les légendes sont des tableaux avec les valeurs.
- Mémoire des 17 conteneurs : une seule teinte (c'est une grandeur, pas une identité).

## Diagnostic

```bash
curl -s http://10.10.10.141:9090/api/v1/targets | jq -r '.data.activeTargets[] | select(.health!="up") | "\(.labels.instance) \(.lastError)"'
curl -s 'http://10.10.10.141:9093/api/v2/alerts?active=true' | jq -r '.[] | "\(.labels.alertname) \(.labels.instance)"'
pct exec 141 -- journalctl -u prometheus -n 30 --no-pager
```

**Exporter du host absent après un redémarrage** (`InstanceDown pve`) : il écoute sur `10.10.10.1`, qui n'existe qu'une fois `vmbr1` monté. La surcharge systemd (`/etc/systemd/system/prometheus-node-exporter.service.d/nexicloud.conf`) le fait attendre le réseau et réessayer toutes les 5 s. `infra/proxmox/setup_host_monitoring.sh` la réinstalle au besoin.
