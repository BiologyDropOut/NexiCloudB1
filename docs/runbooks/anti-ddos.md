# Runbook : anti-DDoS (limitation de débit HAProxy et fail2ban)

## Principe

Deux étages, sur les deux load-balancers (`corp-lb-01/02`), pour tous les sites servis par la VIP :

1. **HAProxy** (`roles/haproxy/templates/haproxy.cfg.j2`) : une stick-table compte les requêtes HTTP par IP source. Au-delà de **500 requêtes en 10 s** (50 req/s, très au-dessus de ce que fait un navigateur, même sur une page WooCommerce), HAProxy répond **429** sans rien transmettre aux backends. `timeout http-request 10s` coupe les clients qui envoient leurs en-têtes au compte-gouttes (Slowloris).
2. **fail2ban** (`roles/fail2ban`) : la jail `haproxy-ratelimit` lit le journal de HAProxy (`_SYSTEMD_UNIT=haproxy.service`, sans rsyslog). Une IP qui reçoit **20 réponses 429 en 60 s** est **bannie 10 minutes** par nftables (`nftables-allports`, table `inet f2b-table`) : elle n'obtient plus aucune réponse du load-balancer.

La vraie IP du client est connue de bout en bout : le NAT du host ne masque pas les connexions entrantes (`infra/proxmox/nat/README.md`, point n° 2).

**Exemptions** (`security_trusted_ips` dans `ansible/group_vars/all/main.yml`) : `ci-01` (le runner interroge Gitea en continu) et `monitor-01` (sondes blackbox), plus `127.0.0.0/8`. Elles s'appliquent aux deux étages.

| Réglage | Variable | Valeur |
|---|---|---|
| Seuil HAProxy | `haproxy_ratelimit_requests` / `haproxy_ratelimit_period` | 500 / 10s |
| Déclenchement du ban | `fail2ban_haproxy_maxretry` / `fail2ban_haproxy_findtime` | 20 réponses 429 / 60 s |
| Durée du ban | `fail2ban_haproxy_bantime` | 600 s |

Limites connues : les stick-tables ne sont pas synchronisées entre les deux load-balancers (pas de section `peers`). Après une bascule de la VIP, les compteurs repartent de zéro sur l'autre, ce qui est sans conséquence pour le PoC. Face à une attaque distribuée (beaucoup d'IP à faible débit) ou volumétrique, il faut une protection en amont (opérateur, CDN) : un seul node ne peut pas absorber un vrai DDoS.

## Opérations

```bash
# Qui est limité ou banni ? (sur le load-balancer qui porte la VIP)
pct exec 115 -- fail2ban-client status haproxy-ratelimit
pct exec 115 -- bash -c 'echo "show table fe_http" | socat stdio /run/haproxy/admin.sock'
pct exec 115 -- nft list set inet f2b-table addr-set-haproxy-ratelimit

# Débannir une IP (sur les deux load-balancers)
for ct in 115 116; do pct exec $ct -- fail2ban-client set haproxy-ratelimit unbanip <ip>; done

# Exempter temporairement une IP (test de charge), jusqu'au prochain rechargement de HAProxy
for ct in 115 116; do
  pct exec $ct -- bash -c 'echo "add acl /etc/haproxy/trusted_src.acl <ip>" | socat stdio /run/haproxy/admin.sock'
  pct exec $ct -- fail2ban-client set haproxy-ratelimit addignoreip <ip>
done

# Exempter durablement une IP : l'ajouter à security_trusted_ips, puis
infra/proxmox/ansible.sh ansible-playbook playbooks/corporate.yml --limit corp_lb
```

Test : `tests/phase-10.sh` (section 10.2) lance `siege -c 200 -t 30S` depuis `test-01`, vérifie son bannissement pendant qu'un client légitime (le host) obtient 100 % de réponses 200, puis lève le ban.
