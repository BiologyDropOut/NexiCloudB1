# Runbook : site Corporate haute disponibilité

## Architecture

```
Internet / LAN ──► 192.168.1.222:80 (DNAT) ──► VIP 10.10.10.110 (VRRP)
                                                │
                           corp-lb-01 (MASTER, prio 150)  corp-lb-02 (BACKUP, prio 100)
                           HAProxy + Keepalived            HAProxy + Keepalived
                                                │ round-robin, health check GET /health
                           corp-web-01 (.111)  corp-web-02 (.112)  corp-web-03 (.113)
```

| Élément | Valeur |
|---|---|
| Rôles Ansible | `nginx_corp` (backends), `haproxy` et `keepalived` (LB), playbook `playbooks/corporate.yml` (importé par `site.yml`) |
| Backends HAProxy | Générés à partir du groupe d'inventaire `corp_web` |
| VRRP | VRRPv3 en unicast, `advert_int 0.5`, `virtual_router_id 51`. La VIP ne reste que sur un nœud dont HAProxy tourne (`chk_haproxy`) |
| Bascule mesurée | ≈ 2,4 s (critère : < 5 s) |
| Page de stats | `http://192.168.1.222:12256/`, utilisateur `admin`, mot de passe `vault_haproxy_stats_password` (`ansible-vault view ansible/group_vars/all/vault.yml`) |
| Tests | `tests/phase-04.sh` (arrête puis redémarre `corp-web-02` et `corp-lb-01`) |

## Bascule du load-balancer

**Automatique** : si `corp-lb-01` tombe (CT arrêté, HAProxy arrêté ou crashé), `corp-lb-02` prend la VIP en environ 2 s. Au retour de `corp-lb-01`, la VIP y revient (préemption par la priorité).

**Manuelle** (maintenance de `corp-lb-01` sans coupure) :
```bash
pct exec 115 -- systemctl stop keepalived      # la VIP part sur corp-lb-02
pct exec 116 -- ip -4 -br a show eth0          # vérifier : 10.10.10.110 présente
# ... maintenance ...
pct exec 115 -- systemctl start keepalived     # la VIP revient sur corp-lb-01
```

**Diagnostic** :
```bash
for c in 115 116; do pct exec $c -- ip -4 -br a show eth0; done          # qui porte la VIP ?
pct exec 115 -- journalctl -u keepalived -n 20 --no-pager                  # transitions MASTER/BACKUP
pct exec 115 -- haproxy -c -f /etc/haproxy/haproxy.cfg                     # syntaxe
curl -s -u admin:<mdp> 'http://10.10.10.115:8404/;csv' | cut -d, -f1,2,18  # état des backends
```

| Symptôme | Cause probable | Action |
|---|---|---|
| VIP présente sur les deux LB (split-brain) | Les LB ne se voient plus en unicast | Vérifier que `ping 10.10.10.116` fonctionne depuis 115, et que `unicast_peer` est correct |
| VIP sur aucun LB | HAProxy arrêté sur les deux, donc `chk_haproxy` échoue | `systemctl status haproxy` sur 115 et 116 |
| Le site répond, mais toujours le même backend | Health checks en échec sur les autres | Stats HAProxy : vérifier `curl http://10.10.10.11x/health` |

## Arrêt d'un backend

HAProxy le retire en environ 2 s (`inter 1s fall 2`). Pendant ce délai, les requêtes qui lui sont envoyées échouent en 1 s (`timeout connect`) puis sont renvoyées vers un autre backend (`retries 2`, `option redispatch`). Le client ne voit donc pas d'erreur.

## Ajouter un backend

Voir la tâche 4.3 (`playbooks/scale_corporate.yml`).
