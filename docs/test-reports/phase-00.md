# Rapport de tests : Phase 0

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 0.1 Audit du node | 2026-09-24 | ✅ 5/5 PASS | `docs/00-audit.md` : ressources, budget, recommandation Gitea |
| 0.2 Sauvegarde config host | 2026-09-24 | ✅ 3/3 PASS | `backups/interfaces-*`, `iptables-*.rules`, `ip6tables-*.rules` (ignorés par Git) |
| 0.3 Outillage | 2026-09-24 | ✅ 9/9 PASS | Paquets Debian 13 via `infra/proxmox/install_tools.sh`. `gitleaks` 8.16 : `version` au lieu de `--version` |
| 0.4 Repo GitHub | 2026-09-24 | ✅ 25/25 PASS | Repo `NexiCloudB1` créé par l'utilisateur (au lieu de `gh repo create nexicloud-poc`), privé. Arborescence, pre-commit (gitleaks vérifié sur un faux secret), `tests/lib.sh`, `run_all.sh` |
| 0.5 CI de lint | 2026-09-24 | ✅ 2/2 PASS | Run `36029710526` vert : yamllint, shellcheck, ansible-lint, hadolint (les deux derniers sans fichier à analyser pour l'instant) |
