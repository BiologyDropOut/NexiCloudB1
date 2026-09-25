# Rapport de tests : Phase 6

Avant la phase, **le node a redémarré** : les 13 CT sont revenus seuls, et `tests/run_all.sh` (phases 0 à 5) est passé entièrement. C'est une première preuve de persistance (VIP, NAT, réplication, DNS).

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 6.1 Serveur Git | 2026-09-25 | ✅ 10/10 PASS (2ᵉ tentative) | Gitea 1.27.3 (SHA-256 vérifié) sur `git-01`, SQLite, 118 Mo de RAM. Choix justifié dans `docs/choix-serveur-git.md`. Web via HAProxy (200 depuis test-01 avec le DNS interne, et via le host), code privé invisible anonymement, inscriptions fermées. SSH : même clé d'hôte sur `git-01:2222`, VIP:31913 et host:31913. Clone + push SSH depuis test-01 vérifiés via l'API. ⚠️ Port 31913 validé. **Port 12123 non ouvert** (web via le port 80). Snapshots `pre-6-1-git` des LB et de dns-01. 1ʳᵉ tentative : tests trop naïfs (403 de refus non accepté, page d'inscription en 200 avec seulement un message). Ils vérifient maintenant le contenu |
| 6.2 Code de la boutique versionné | 2026-09-25 | ✅ 3/3 PASS (1ʳᵉ tentative) | `nexicloud/shop-theme-plugins` privé, branches `main` et `develop`, plugin `nexicloud-demo` (bannière de pied de page, texte dans une constante pour la phase 7). Création idempotente via l'API (2ᵉ exécution `changed=0`) |

Non-régression : `tests/phase-02.sh` attendait `git` → `10.10.10.131` en dur. La valeur attendue est maintenant lue dans `docs/ip-plan.md`, où `git` pointe vers la VIP.
