# Rapport de tests : Phase 12 (preuve de reproductibilité)

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 12.1 Reconstruction depuis zéro | 2026-09-28 | ✅ `tests/run_all.sh` entièrement vert (phases 0 à 11) après la reconstruction | Validation humaine, sauvegarde complète « avant-12.1 » des 16 CT, **destruction des 16 CT** (tous sauf `ansible-01`, le CT de management), puis **redéploiement uniquement depuis le dépôt** avec `make deploy`. Le réseau du host n'a pas été touché (déjà conforme). 4 tentatives, la 4ᵉ autorisée explicitement par l'humain (détail ci-dessous). Chaque échec a révélé un défaut de reproductibilité invisible sur une infrastructure déjà en place, et chacun a été corrigé dans le code |
| 12.2 Release | 2026-09-28 | ✅ `v1.0` publiée | Tag `v1.0` et release GitHub. Changelog généré à partir des commits Conventional Commits par `tools/changelog.sh` (regroupés par phase et par type), versionné dans `CHANGELOG.md`. CI de lint verte sur le commit de la release |

## Chronologie de la reconstruction

| Heure | Étape | Durée |
|---|---|---|
| 10:53:24 | Sauvegarde complète (`vzdump` des 16 CT, dump, binlogs, uploads). Archives vérifiées, `/root/.cache/rollback-manifest.txt` | 4 min |
| 10:57:41 | Destruction des 16 CT (`pct destroy --purge`) | 57 s |
| 10:58:47 | Essai 1 : `make deploy` | 4 min, échec |
| 11:07:06 | Essai 2 | 2 min 30, arrêté |
| 11:10:34 | Essai 3 | 36 min 28, échec aux derniers plays |
| 11:58:52 | Essai 4 (reprise, idempotente) | **7 min 51, succès** |
| 12:07 à 12:48 | `make test` : 2 corrections (phases 8 et 9), puis `make test` final | ≈ 17 min par exécution |

**Temps mesurés** :
- Délai réel entre la destruction et une infrastructure complète, **corrections comprises** : **68 min**.
- Durée estimée d'un **déploiement complet en un seul passage**, avec le code corrigé : **≈ 40 à 45 min**. C'est l'essai 3 (36 min 28, jusqu'aux 4 derniers plays), plus la fin de `site.yml` et les sauvegardes. Les 15 CT neufs installent leurs paquets en parallèle sur 8 vCPU virtualisés, et le premier play (`common`) représente à lui seul environ 30 min.
- Vérification complète (`make test`) : **≈ 17 min**.

## Défauts de reproductibilité découverts et corrigés

| Essai | Symptôme | Cause | Correction |
|---|---|---|---|
| 1 | `dns-01` : « Temporary failure resolving deb.debian.org » à l'installation d'Unbound | Le rôle `common` pointe le résolveur de `dns-01` vers lui-même (`127.0.0.1`) **avant** que le rôle `unbound` l'installe. Invisible lors de la construction initiale : Unbound avait été installé en phase 2, avant le rôle `common` | `host_vars/dns-01.yml` : résolveur de secours `1.1.1.1` après `127.0.0.1`. `deploy.sh` configure `dns-01` en premier dès qu'il ne répond pas |
| 2 | L'étape « configurer `dns-01` d'abord » était sautée | Mon test `dns_ok` était faux : `dig +short` écrit aussi ses erreurs sur la sortie standard, donc la sortie n'était jamais vide. Arrêté avant tout effet | `dns_ok` exige une adresse IPv4. Le bootstrap porte maintenant sur **tout CT sans compte `nexiadmin`**, et plus seulement sur les CT créés pendant la même exécution, pour que la reprise après un échec fonctionne |
| 3 | `git fetch` du code de la boutique sur `ansible-01` : « REMOTE HOST IDENTIFICATION HAS CHANGED » | `ansible-01`, conservé, connaissait l'ancienne clé SSH du Gitea détruit, sous `[git.nexicloud.sio]:31913`. `deploy.sh` n'oubliait que les clés des CT sous leur IP et leur nom | `deploy.sh` oublie aussi cette entrée quand `git-01` est recréé. Pour la reprise, la vraie clé a été lue dans `git-01` par `pct exec` (canal de confiance) puis inscrite, au lieu d'accepter aveuglément la clé présentée sur le réseau |
| `make test` | Phase 9 : `Table 'wordpress.wp_wc_orders' doesn't exist` | WooCommerce n'active son stockage HPOS (tables `wp_wc_orders`) sur une boutique neuve qu'après une requête web ultérieure. L'ancienne base était en HPOS, la nouvelle en stockage « posts » : **le résultat dépendait du hasard** | Rôle `shop_web` : HPOS activé explicitement (`wp wc hpos enable`), idempotent |
| `make test` | Phase 8 : « dashboard not in sync » | 1) Le test comparait le numéro de version du tableau de bord, qui est un compteur interne de Grafana (il repart à 1 sur une base neuve). 2) La nouvelle comparaison par contenu n'était pas entre guillemets dans `[[ == ]]` : les requêtes contiennent `[a-z].*`, interprété comme un motif glob | Comparaison des titres et des requêtes de chaque panneau, membre droit entre guillemets |

Autres corrections préparées avant la reconstruction (commit `a488a11`) : oubli des clés d'hôte des CT recréés sur le contrôleur, mise de côté de l'archive des binlogs de l'ancien maître (`binlogs-before-*` : même nom de fichier `mariadb-bin.000001` sur le nouveau maître), et création de `ansible-01` avec un résolveur public.

## Écart à `CLAUDE.md`

La règle « 3 tentatives maximum, puis rollback et arrêt » a été atteinte à la fin de l'essai 3. L'humain a été consulté et a **autorisé explicitement une 4ᵉ tentative** : le défaut était identifié, la correction triviale et l'infrastructure presque entièrement reconstruite. Sans cette autorisation, les 16 CT auraient été restaurés depuis les archives « avant-12.1 ».

## Ce qui a été recréé, ce qui a été perdu

- **Recréé à l'identique par le code** : les 16 CT (mêmes CTID, IP, ressources), toute la configuration, le site Corporate, la boutique (WordPress, WooCommerce et produits de démonstration réimportés), Gitea avec le dépôt `shop-theme-plugins` réensemencé et ses branches `main` et `develop`, le runner CI, le staging (image Docker reconstruite), la supervision et son tableau de bord, le pare-feu, les certificats (réémis par la même CA interne, donc toujours reconnus par les postes qui l'ont importée) et les jobs de sauvegarde.
- **Perdu (données sans valeur de production dans le PoC)** : l'historique Prometheus (7 jours), les journaux des CT, l'historique des commits de test de Gitea et le compte `smoketest`, recréé par le test de la phase 6.
- **Conservé sur le host** : les uploads de la boutique (bind mount), toutes les sauvegardes, dont celles « avant-12.1 », et l'archive des binlogs de l'ancien maître (`binlogs-before-*`).
