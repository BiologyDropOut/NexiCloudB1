# Runbook : DNS (`dns-01`, CTID 101)

| Élément | Valeur |
|---|---|
| Service | Unbound, sur `10.10.10.101:53` (UDP et TCP) |
| Zone locale | `nexicloud.sio`, statique : elle ne fuit jamais vers l'extérieur |
| Résolution externe | Forwarding vers 1.1.1.1 et 9.9.9.9 |
| Clients autorisés | `10.10.10.0/24` et localhost. Tous les autres reçoivent REFUSED |
| Configuration | `infra/proxmox/files/dns-01/nexicloud.conf` (poussée dans `/etc/unbound/unbound.conf.d/`) |
| Déploiement | `infra/proxmox/provision_dns.sh` (idempotent). Rôle Ansible `unbound` à partir de la tâche 3.3 |
| Tests | `tests/phase-02.sh` |

## Ajouter ou modifier un enregistrement

1. Mettre à jour `docs/ip-plan.md` (source de vérité).
2. Ajouter les lignes `local-data` (A) et `local-data-ptr` (PTR) dans `nexicloud.conf`.
3. Lancer `infra/proxmox/provision_dns.sh`. Il pousse le fichier, lance `unbound-checkconf`, puis redémarre Unbound seulement si le fichier a changé.
4. Lancer `tests/phase-02.sh`, qui vérifie que chaque CT du plan résout dans les deux sens.

## Diagnostic

```bash
dig @10.10.10.101 www.nexicloud.sio +short               # zone locale
dig @10.10.10.101 debian.org +short                      # forwarding
pct exec 101 -- unbound-checkconf                        # syntaxe
pct exec 101 -- journalctl -u unbound -n 50 --no-pager   # logs
pct exec 101 -- unbound-control stats_noreset | head     # si unbound-control est configuré
```

| Symptôme | Cause probable | Action |
|---|---|---|
| `status: REFUSED` depuis un CT | IP du CT hors de `10.10.10.0/24` | Vérifier `net0` du CT (`pct config <id>`) |
| Timeout | Unbound arrêté, ou CT 101 arrêté | `pct start 101`, puis `pct exec 101 -- systemctl restart unbound` |
| Les noms locaux marchent, pas les externes | NAT du host ou forwarders injoignables | `pct exec 101 -- ping -c1 1.1.1.1`, `systemctl status nft-portfw` sur le host |
| `SERVFAIL` sur des domaines externes | Échec DNSSEC, souvent une horloge décalée | `pct exec 101 -- date` (le CT utilise l'horloge du host) |
