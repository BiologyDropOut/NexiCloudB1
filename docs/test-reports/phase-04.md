# Rapport de tests : Phase 4

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 4.1 Trois backends Nginx | 2026-09-24 | ✅ 12/12 PASS (1ʳᵉ tentative) | `corp-web-01..03` (CT 111-113, 256 Mo). En-tête `X-Backend`, gzip, cache navigateur de 7 jours sur les ressources statiques, `worker_connections 1024`, vraie IP client (`real_ip` depuis les LB) |
| 4.2 HAProxy + Keepalived | 2026-09-24 | ✅ 10/10 PASS (1ʳᵉ tentative, 3 exécutions consécutives) | 30 requêtes sur la VIP réparties 10/10/10. `corp-web-02` arrêté : 30/30 HTTP 200 (`timeout connect 1s` + `redispatch`). `corp-lb-01` arrêté : VIP sur `corp-lb-02` en **2,4 s** (VRRPv3, `advert_int 0.5`), service 10/10, puis retour de la VIP. ⚠️ Redirections validées : 80 → VIP:80 et 12256 → VIP:8404 (stats : 401 sans identifiants, mot de passe dans ansible-vault, créé à cette étape). Première mesure à 4,1 s avec `advert_int 1` : marge jugée trop faible, passage en VRRPv3 |
