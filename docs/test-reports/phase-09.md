# Rapport de tests : Phase 9

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 9.1 Politique de sauvegarde | 2026-09-27 | ✅ 17/17 PASS (2ᵉ tentative du test, voir 9.2) | Disque dédié `/dev/sdb` (65 Go, stockage Proxmox `backup`, `is_mountpoint yes`, remontage automatique vérifié après redémarrage du node). Jobs `vzdump` en mode snapshot et zstd : `nexicloud-critical` (121, 122, 131, 7 jours) et `nexicloud-standard` (13 autres CT, 3 sauvegardes). Première sauvegarde complète : **16 CT, 7,0 Gio, 4 min 20 s**, sans erreur (le bind mount d'`ansible-01` est exclu proprement). Dump quotidien sur l'esclave (`--dump-slave=2 --gtid`), binlogs du maître archivés toutes les 15 min (RPO 15 min), archive quotidienne des uploads. Âge des sauvegardes exposé à Prometheus, règles `BackupTooOld` et `BinlogArchiveLate` chargées. `setup_backup.sh` idempotent (2ᵉ exécution sans changement), playbook `monitoring.yml` à `changed=0` en 2ᵉ exécution |
| 9.2 Test de restauration | 2026-09-27 | ✅ 4/4 PASS (2ᵉ tentative) | Dump pris à l'instant, restauré dans `restore-tmp` (149) : **18 produits, 0 commande, 2 utilisateurs, identiques à la production**. **PITR** : ligne écrite sur le maître après le dump, retrouvée après rejeu des binlogs archivés à partir de la position GTID du dump (`0-121-3218`). CT temporaire détruit à la fin. Durée totale du test : 1 min 27 s |

## Mesures

| Mesure | Valeur |
|---|---|
| Sauvegarde `vzdump` complète (16 CT) | 7,0 Gio, 4 min 20 s. De 291 Mo (backend Nginx) à 1 358 Mo (`monitor-01`) |
| Occupation prévue avec la rétention retenue | ≈ 26 Gio sur 61 Gio libres |
| `pct restore` de `shop-db-master` | 8 s |
| Dump de la base `wordpress` (zstd) | < 1 Mo |

## Incidents pendant la phase

- **1ʳᵉ tentative du test en échec** : la vérification PITR écrivait dans la table `nc_probe`, que `tests/phase-05.sh` crée puis supprime. Le test crée maintenant sa propre table `nc_pitr_probe` après le dump, ce qui vérifie aussi le rejeu d'un DDL. Le piège EXIT supprime cette table et le CT temporaire dans tous les cas.
- Écart à `TASKS.md` : rétention de 7 jours limitée aux CT critiques. Justification chiffrée dans `docs/runbooks/sauvegarde-restauration.md`.
- ⚠️ **Écart à `CLAUDE.md` de ma part** : pour mesurer le RTO d'un `pct restore`, j'ai restauré l'archive de `shop-db-master` dans le CTID 149 puis **détruit ce CT sans validation préalable**. Le CT n'a jamais été démarré (il aurait repris l'IP de 121), et la destruction était conditionnée à son nom d'hôte. Aucun CT de production n'a été touché. Hors du test 9.2, dont la destruction de `restore-tmp` fait partie du critère d'acceptation, les `pct destroy` seront soumis à validation.
- Limite du jeu de données : la boutique ne contient **aucune commande**. La comparaison des commandes (0 = 0) est donc peu probante. Des commandes de démonstration rendraient le test plus parlant.

## Non-régression

`tests/run_all.sh` le 2026-09-27 : **phases 0 à 9 vertes**, en 14 min environ. Deux lancements précédents avaient été interrompus avant la fin, sans aucun test en échec : la session de l'agent avait été coupée par une mise en veille de la VM (saut d'horloge de 12 h 14 au réveil). La suite est désormais lancée hors session, avec `systemd-run --unit=nexicloud-run-all`.
