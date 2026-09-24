# Runbook : DNS (`dns-01`, CTID 101)

| Élément | Valeur |
|---|---|
| Service | Unbound, sur `10.10.10.101:53` (UDP et TCP) |
| Zone locale | `nexicloud.sio`, statique : elle ne fuit jamais vers l'extérieur |
| Résolution externe | Forwarding vers 1.1.1.1 et 9.9.9.9 |
| Clients autorisés | `10.10.10.0/24` et localhost (vue interne). `192.168.1.0/24` (vue « maison »). Tous les autres reçoivent REFUSED (vmbr2, Tailscale, Internet) |
| Configuration | Rôle Ansible `unbound` : template `ansible/roles/unbound/templates/nexicloud.conf.j2`, données dans `ansible/group_vars/dns.yml`, rendu dans `/etc/unbound/unbound.conf.d/nexicloud.conf` |
| Déploiement | `infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml --limit dns` (idempotent, `unbound-checkconf` avant écriture) |
| Tests | `tests/phase-02.sh` |

## Accès depuis le réseau maison (vue « maison »)

**Décision validée par l'utilisateur le 2026-09-24.** C'est un écart au critère 2.1 (« le DNS refuse les requêtes venant de l'extérieur du réseau interne ») : le réseau maison `192.168.1.0/24` est considéré comme un réseau de confiance.

- Le host redirige `192.168.1.222:53` (UDP et TCP) vers `10.10.10.101:53` (`infra/proxmox/nat/port-forwards.list`). La source n'est pas NATée, donc Unbound voit l'IP réelle du client.
- Les clients `192.168.1.0/24` reçoivent la vue `home`. Seuls les services exposés (`www`, `boutique`, `git`, `staging`, `monitor`) existent, et ils pointent tous vers `192.168.1.222`. Les noms des CT internes et la zone inverse `10.10.10.x` répondent NXDOMAIN : la topologie interne n'est pas divulguée. Les autres domaines sont résolus normalement.
- Les CT continuent de recevoir les IP internes `10.10.10.x`.
- Pas de résolveur ouvert : `0.0.0.0/0 refuse`. Tailscale et vmbr2 sont refusés (vérifié par `tests/phase-02.sh`). Ne **jamais** rediriger le port 53 depuis Internet sur la box.

Configuration côté maison, en transfert conditionnel (recommandé : le reste du réseau maison ne dépend pas du PoC) :

| DNS maison | Réglage |
|---|---|
| Pi-hole v6 (utilisé à la maison, `192.168.1.250`) | En shell sur le Pi-hole : `pihole-FTL --config misc.dnsmasq_lines '["server=/nexicloud.sio/192.168.1.222"]'`. L'interface web refuse de modifier ce paramètre, et `/etc/dnsmasq.d/` est ignoré par défaut en v6. Sans shell : Settings → DNS → Conditional forwarding, avec `true,192.168.1.222/32,192.168.1.222,nexicloud.sio` |
| Pi-hole v5 | Fichier `/etc/dnsmasq.d/05-nexicloud.conf` : `server=/nexicloud.sio/192.168.1.222`, puis `pihole restartdns` |
| dnsmasq / OpenWrt | `server=/nexicloud.sio/192.168.1.222` |
| AdGuard Home | Settings → DNS settings → Upstream : `[/nexicloud.sio/]192.168.1.222` |
| Poste isolé (test) | DNS de la carte réseau = `192.168.1.222` (tout est résolu, mais le poste dépend alors du PVE) |

Vérification depuis un PC de la maison : `nslookup www.nexicloud.sio 192.168.1.222` doit répondre `192.168.1.222`.

Pièges rencontrés :
- Un **Local DNS Record** Pi-hole `nexicloud.sio` ne couvre que ce nom exact (pas `www.nexicloud.sio`) et ne transfère rien au PVE.
- Diagnostic côté PVE : `conntrack -L -p udp --dport 53 | grep 192.168.1.250` doit montrer `src=192.168.1.250 dst=192.168.1.222 … src=10.10.10.101`. Si le Pi-hole répond NXDOMAIN avec pour autorité `a.root-servers.net`, c'est qu'il n'a pas transféré la zone.

## Ajouter ou modifier un enregistrement

1. Mettre à jour `docs/ip-plan.md` (source de vérité).
2. Ajouter l'entrée dans `ansible/group_vars/dns.yml` : `unbound_hosts` pour un CT (A + PTR générés), `unbound_services` pour un nom de service. S'il s'agit d'un service exposé par une redirection de port, l'ajouter aussi dans `unbound_home_view.services`.
3. Lancer `infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml --limit dns`. Le template est validé par `unbound-checkconf`, et Unbound n'est redémarré que si le fichier a changé.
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
