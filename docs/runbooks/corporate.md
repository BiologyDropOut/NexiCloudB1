# Runbook : site Corporate haute disponibilité

## Architecture

```
Internet / LAN ──► 192.168.1.222:443 (DNAT, :80 → 301) ──► VIP 10.10.10.110 (VRRP)
                                                │
                           corp-lb-01 (MASTER, prio 150)  corp-lb-02 (BACKUP, prio 100)
                           HAProxy + Keepalived            HAProxy + Keepalived
                                                │ round-robin, health check GET /health
                           corp-web-01 (.111)  corp-web-02 (.112)  corp-web-03 (.113)  corp-web-04 (.114, scale-out)
```

| Élément | Valeur |
|---|---|
| Rôles Ansible | `nginx_corp` (backends), `haproxy` et `keepalived` (LB), playbook `playbooks/corporate.yml` (importé par `site.yml`) |
| Backends HAProxy | Générés à partir du groupe d'inventaire `corp_web` |
| VRRP | VRRPv3 en unicast, `advert_int 0.5`, `virtual_router_id 51`. La VIP ne reste que sur un nœud dont HAProxy tourne (`chk_haproxy`) |
| Bascule mesurée | ≈ 2,4 s (critère : < 5 s) |
| Page de stats | `https://192.168.1.222:12256/`, utilisateur `admin`, mot de passe `vault_haproxy_stats_password` (`ansible-vault view ansible/group_vars/all/vault.yml`) |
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
curl -s -u admin:<mdp> 'https://10.10.10.115:8404/;csv' | cut -d, -f1,2,18 # état des backends (CA interne)
```

| Symptôme | Cause probable | Action |
|---|---|---|
| VIP présente sur les deux LB (split-brain) | Les LB ne se voient plus en unicast | Vérifier que `ping 10.10.10.116` fonctionne depuis 115, et que `unicast_peer` est correct |
| VIP sur aucun LB | HAProxy arrêté sur les deux, donc `chk_haproxy` échoue | `systemctl status haproxy` sur 115 et 116 |
| Le site répond, mais toujours le même backend | Health checks en échec sur les autres | Stats HAProxy : vérifier `curl http://10.10.10.11x/health` |

## Arrêt d'un backend

HAProxy le retire en environ 2 s (`inter 1s fall 2`). Pendant ce délai, les requêtes qui lui sont envoyées échouent en 1 s (`timeout connect`) puis sont renvoyées vers un autre backend (`retries 2`, `option redispatch`). Le client ne voit donc pas d'erreur.

## Ajouter un backend (scale-out)

```bash
# 1. Déclarer le backend dans l'inventaire (groupe corp_web), puis commiter.
#    INDISPENSABLE : HAProxy est généré à partir de ce groupe. Un backend absent
#    de l'inventaire est retiré de HAProxy au prochain site.yml.
# 2. Le créer et l'inscrire (CT via l'API Proxmox, bootstrap, rôles, reload des LB un par un) :
infra/proxmox/ansible.sh ansible-playbook playbooks/scale_corporate.yml -e scale_backend=corp-web-05 -e scale_ctid=117
```

- Le CT est créé par `ansible-01` avec le token `agent@pve!nexicloud` (secret dans le vault, TLS vérifié avec `playbooks/files/pve-root-ca.pem`).
- HAProxy est rechargé **un LB à la fois** (`serial: 1`) avec `expose-fd listeners` : les sockets d'écoute sont transmis au nouveau processus, donc aucune connexion n'est refusée. Mesure : 555/555 HTTP 200 pendant 6 rechargements, et 583/583 pendant une réinscription réelle de `corp-web-04`.
- Choisir un CTID libre dans la plage 110-119 et l'ajouter à `docs/ip-plan.md`, à `ansible/group_vars/dns.yml` et à `infra/proxmox/cts.list` (sinon `make deploy` ne le recréerait pas après une reconstruction).
- Aucun certificat à changer : le TLS est terminé sur les load-balancers.
- Vérifier : `tests/phase-04.sh` (le nouveau backend doit apparaître dans la répartition), puis relancer `infra/proxmox/ansible.sh ansible-playbook playbooks/monitoring.yml`, qui ajoute sa collecte `node_exporter` et sa sonde blackbox (générées à partir de l'inventaire), et vérifier dans Grafana que la cible est UP.
