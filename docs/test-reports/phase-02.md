# Rapport de tests : Phase 2

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 2.1 `dns-01` avec Unbound | 2026-09-24 | ✅ 33/33 PASS (1ʳᵉ tentative) | CT 101 créé via `create_ct.sh`, Unbound configuré par `provision_dns.sh` (idempotent). A et PTR de chaque CT de `docs/ip-plan.md`, noms de services, forwarding (`debian.org`), NXDOMAIN sans fuite. Requêtes depuis 192.168.1.222 et 172.16.1.1 : REFUSED. Port 53 non exposé |
