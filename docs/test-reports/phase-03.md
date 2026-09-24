# Rapport de tests : Phase 3

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 3.1 Contrôleur Ansible | 2026-09-24 | ✅ 10/10 PASS (2ᵉ tentative) | `ansible-01` (CT 102) créé par `bootstrap_ansible.sh`, repo monté en lecture seule, clé ed25519 propre au CT. Inventaire : groupes `mgmt`, `test`, `dns`, `corp_web`, `corp_lb`, `shop_web`, `shop_db`, `dev`, `monitoring`. 1ʳᵉ tentative : bug du test (`ansible-inventory --list` omet les groupes vides) |
| 3.2 Rôle `common` | 2026-09-24 | ✅ 24/24 PASS (1ʳᵉ tentative) | `ansible all -m ping` 3/3. 2ᵉ exécution de `site.yml` : `changed=0` partout. `ansible-lint` passe en profil `production`. Root SSH refusé, `nexiadmin` par clé + sudo, pas d'authentification par mot de passe, `unattended-upgrades`, Europe/Paris, `tmp.mount` masqué. Snapshots `pre-3-2-common` des CT 100 et 101 (impossible pour le 102 à cause du bind mount, voir le runbook). **Horloge du host corrigée** : 814 s de retard (VM VirtualBox après une mise en veille), désormais `makestep 1 -1` |
