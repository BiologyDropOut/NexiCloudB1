# Rapport de tests : Phase 1

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 1.1 Plan d'adressage | 2026-09-24 | ✅ 37/37 PASS | `docs/ip-plan.md` : 19 CT, la VIP `.110` et le CT temporaire `.149`. Les CTID et hostnames sont extraits automatiquement de `TASKS.md`. Ports exposés calculés par `nft-portfw.sh` en bac à sable |
| 1.2 ⚠️ Bridge `vmbr1` et NAT | 2026-09-24 | ✅ 12/12 PASS | Validé par l'utilisateur, appliqué avec `infra/proxmox/setup_network.sh`. Seuls changements : `vmbr1` et sa route. iptables (Tailscale) identique avant et après. Script idempotent (2ᵉ exécution sans doublon) et redémarrage du service `nft-portfw` vérifié |
| 1.3 Script de création de CT | 2026-09-24 | ✅ 3/3 PASS (2ᵉ tentative) | `infra/proxmox/create_ct.sh` passe par l'API avec le token `agent@pve!nexicloud`. 1ʳᵉ tentative refusée (`VM.Config.Options` sur `/vms/100`) : Proxmox contrôle les `tags` sans tenir compte du pool, ils sont donc posés après la création. Autre limite relevée dans `PVE::LXC` : les features autres que `nesting` sont réservées à root@pam (appliquées avec `pct set` et journalisées) |
| 1.4 CT de test (CTID 100) | 2026-09-24 | ✅ 8/8 PASS (2ᵉ tentative) | `test-01` : Debian 13.1, unprivileged, dans le pool. Ping de la passerelle et de 1.1.1.1, `apt update` OK. ⚠️ Redirection 24132 → `10.10.10.100:22` validée par l'utilisateur, versionnée dans `infra/proxmox/nat/port-forwards.list`. La clé d'hôte SSH vue sur le port 24132 est celle du CT (le contrôle négatif avec la clé du host diffère). 1ʳᵉ tentative : bug du test (`ssh-keyscan` affiche une ligne de commentaire) |
