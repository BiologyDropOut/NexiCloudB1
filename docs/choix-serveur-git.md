# Choix du serveur Git : Gitea

**Décision : Gitea** (tâche 6.1), et non GitLab CE.

## Critère de `TASKS.md`

GitLab CE uniquement si l'audit 0.1 montre **au moins 6 Go de RAM libres**, sinon Gitea.

| Mesure | Valeur |
|---|---|
| RAM totale du node | 9,7 Gio (VM VirtualBox) |
| RAM disponible à vide (audit 0.1) | 7,8 Gio |
| RAM disponible au moment du choix (15 CT en service, phase 6) | 6.6 Gio |
| Besoin de GitLab CE (doc officielle) | 4 Go minimum, 8 Go recommandés |
| Besoin mesuré de Gitea sur `git-01` | **278 Mo** |

Les 6 Go ne sont disponibles qu'à vide. Une fois l'infrastructure déployée, GitLab CE seul consommerait plus de la moitié de la RAM restante et pousserait le node sous le seuil d'arrêt de 15 % de RAM libre fixé dans `CLAUDE.md`.

## Ce que Gitea apporte au PoC

- **Léger** : un binaire Go et une base SQLite, avec 512 Mo alloués au CT.
- **CI intégrée** : Gitea Actions (syntaxe compatible GitHub Actions), avec `act_runner` en phase 7. Pas besoin de Jenkins.
- **Reproductible** : le rôle Ansible `gitea` épingle la version et vérifie le SHA-256 du binaire.
- **Sécurisé** : inscriptions fermées, connexion obligatoire pour consulter le code (`REQUIRE_SIGNIN_VIEW`), dépôts privés par défaut, mots de passe hachés en argon2, secrets dans ansible-vault.

## Ce que l'on perd par rapport à GitLab

Registre de conteneurs intégré (Gitea en propose un, mais plus simple), fonctions de gestion de projet avancées (epics, roadmaps), écosystème CI plus riche. Aucune n'est requise par le PoC.
