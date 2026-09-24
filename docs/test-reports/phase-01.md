# Rapport de tests : Phase 1

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 1.1 Plan d'adressage | 2026-09-24 | ✅ 37/37 PASS | `docs/ip-plan.md` : 19 CT, la VIP `.110` et le CT temporaire `.149`. Les CTID et hostnames sont extraits automatiquement de `TASKS.md`. Ports exposés calculés par `nft-portfw.sh` en bac à sable |
| 1.2 ⚠️ Bridge `vmbr1` et NAT | 2026-09-24 | ✅ 12/12 PASS | Validé par l'utilisateur, appliqué avec `infra/proxmox/setup_network.sh`. Seuls changements : `vmbr1` et sa route. iptables (Tailscale) identique avant et après. Script idempotent (2ᵉ exécution sans doublon) et redémarrage du service `nft-portfw` vérifié |
