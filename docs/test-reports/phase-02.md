# Rapport de tests : Phase 2

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 2.1 `dns-01` avec Unbound | 2026-09-24 | ✅ 33/33 PASS (1ʳᵉ tentative) | CT 101 créé via `create_ct.sh`, Unbound configuré par `provision_dns.sh` (idempotent). A et PTR de chaque CT de `docs/ip-plan.md`, noms de services, forwarding (`debian.org`), NXDOMAIN sans fuite. Requêtes depuis 192.168.1.222 et 172.16.1.1 : REFUSED. Port 53 non exposé |
| 2.1 bis Vue « maison » ⚠️ | 2026-09-24 | ✅ 55/55 PASS (1ʳᵉ tentative). Validé de bout en bout depuis le Pi-hole maison (192.168.1.250) après configuration de `misc.dnsmasq_lines` | Validé par l'utilisateur. Snapshot `pre-dns-home-view` de CT 101 pris avant la modification. Redirection `192.168.1.222:53` UDP et TCP vers dns-01 (`port-forwards.list`). Vue `home` pour `192.168.1.0/24` : services → 192.168.1.222, noms internes et zone inverse → NXDOMAIN, récursion OK. Toujours refusés : vmbr2 et Tailscale. ACL vérifiée (pas de résolveur ouvert). La vue interne des CT est inchangée. DNAT désormais jamais appliqué au loopback |
