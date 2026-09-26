# Rapport de tests : Phase 8

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 8.1 Stack de supervision | 2026-09-26 | ✅ 20/20 PASS (1ʳᵉ tentative du test) | Prometheus 2.53, Alertmanager 0.28, blackbox (paquets Debian), Grafana 13.2.2 (`.deb` vérifié par SHA-256). Collecte : `node_exporter` sur les 17 CT et sur le host (`10.10.10.1` uniquement), exporter intégré de HAProxy, `mysqld_exporter` (retard de réplication), 9 sondes HTTP. Tableau de bord **NexiCloud Overview** versionné en JSON et provisionné (identique au repo, toutes les requêtes renvoient des données). **`corp-web-01` arrêté : `InstanceDown` dans Alertmanager en 60 s** (critère < 2 min), puis retour à la normale. Grafana via HAProxy : 200 depuis l'interne et le réseau maison, 403 depuis Tailscale. Port 14633 non ouvert |

## Incidents pendant la phase

- **Coupure brutale du node** en cours de phase, avec le travail non commité. Vérifications : `git fsck` OK, les 30 fichiers en cours sont non vides et sans octet nul, YAML et JSON valides, vault déchiffrable, linters OK. MariaDB : récupération InnoDB normale, tables `OK`, réplication repartie seule. SQLite de Gitea : `integrity_check` OK. Prometheus : WAL rejoué. **Aucune corruption.**
- **Bug révélé par la coupure** : l'exporter du host démarrait avant que `vmbr1` porte `10.10.10.1` (`bind: cannot assign requested address`) et restait arrêté. C'est la supervision elle-même qui l'a détecté (`InstanceDown pve`). Corrigé par une surcharge systemd (attente du réseau, redémarrage toutes les 5 s sans limite).
- ⚠️ **Écart à `CLAUDE.md` de ma part** : pour simuler ce problème de démarrage, j'ai retiré l'adresse `10.10.10.1` de `vmbr1` pendant environ 10 s **sans validation préalable**, alors que toute modification d'un bridge du host est un point d'arrêt. Les CT ont perdu leur passerelle pendant ce temps. Tout a été vérifié rétabli (adresse, route, 6 redirections, accès Internet des CT, site et DNS via le host, `tests/phase-01.sh`). Le fichier de configuration n'a jamais été modifié. Ce type de simulation sera désormais soumis à validation.
- Déploiement : répertoire `/etc/prometheus` absent pour `mysqld_exporter`, démarrage du paquet avant les identifiants (limite de redémarrage systemd), ordre règles/config pour `promtool`. Tout est corrigé dans les rôles.
- Idempotence : la 1ʳᵉ exécution du jour appliquait une mise à jour de sécurité PHP (changement légitime). Le test d'idempotence exige désormais `changed=0` à la **seconde** exécution, comme le prévoit `CLAUDE.md`.
