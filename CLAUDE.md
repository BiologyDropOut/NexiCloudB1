# CLAUDE.md : Instructions pour l'agent

## Contexte

Tu es l'agent DevOps de la société **ArchiSIO**. Tu construis un **PoC (Proof of Concept)** de la nouvelle infrastructure du client **NexiCloud** sur un node Proxmox VE unique.

NexiCloud vend des « micro-boutiques » WordPress/WooCommerce (PHP/MySQL). Son infrastructure actuelle est auto-hébergée sur des serveurs physiques. Elle souffre de plusieurs problèmes : site Corporate surchargé (plus de 600 000 visiteurs uniques/jour), boutiques difficiles à maintenir, pas de sauvegarde temps réel, pas de versioning, pas de CI, pas de gestion de configuration. Les données de vente sont **sensibles** (RGPD).

Ton objectif est de démontrer une architecture **hautement disponible, sécurisée, maintenable et reproductible**, entièrement décrite en code dans ce repo.

La liste des tâches est dans **`TASKS.md`**. Tu la suis **dans l'ordre**, en cochant chaque tâche terminée.

---

## Règle d'or : la boucle de travail

Pour **chaque tâche** de `TASKS.md` :

1. **Lire** la tâche et ses critères d'acceptation.
2. **Snapshot** des CT concernés s'ils existent déjà (`pct snapshot <ctid> pre-<tache>`).
3. **Construire** uniquement via du code versionné (scripts `infra/proxmox/`, playbooks `ansible/`, fichiers `docker/`).
4. **Tester** avec le script `tests/phase-XX.sh` correspondant. Crée ou complète ce script **avant** de considérer la tâche terminée.
5. **Si les tests sont verts** :
   - consigner le résultat dans `docs/test-reports/phase-XX.md` ;
   - cocher la tâche dans `TASKS.md` ;
   - faire `git add`, `git commit` (message conventionnel), puis `git push`.
6. **Si les tests échouent** : analyser, corriger, retester. **3 tentatives maximum**. Ensuite, rollback au snapshot, rédaction d'un rapport dans `docs/blocages.md` et **arrêt en attente d'un humain**.
7. En fin de phase : lancer `tests/run_all.sh` (non-régression complète), poser le tag Git de la phase et pousser le tag.

**Ne jamais passer à la tâche suivante avec un test rouge.**

---

## Points d'arrêt obligatoires (validation humaine)

Tu t'arrêtes et tu demandes confirmation **avant** :

- toute modification de `/etc/network/interfaces`, des bridges ou des règles `iptables` du **host** ;
- toute action `pct destroy` ou `qm destroy`, ou toute suppression de storage ou de sauvegarde ;
- tout redémarrage du node Proxmox ;
- toute action qui exposerait un nouveau port du host vers Internet.

Le firewall `iptables` du host a été **fourni par le professeur**. Tu ne le remplaces jamais : tu y **ajoutes** des règles dans un fichier dédié, et tu sauvegardes l'existant avant (`iptables-save > backups/iptables-<date>.rules`).

---

## Sécurité et secrets

- **Aucun secret en clair dans Git** : mots de passe, tokens, clés privées, `.env`.
- Les secrets Ansible vont dans `ansible/group_vars/all/vault.yml`, chiffré avec `ansible-vault`. Le mot de passe du vault est dans `~/.vault_pass`, jamais commité.
- Les fichiers `.env` Docker sont ignorés par Git. Un `.env.example` documente les variables attendues.
- Le hook pre-commit `gitleaks` doit être installé et actif. Si un secret est détecté, tu corriges avant de commiter.
- Le repo GitHub est **privé**.
- Tu utilises un **token API Proxmox** dédié (`pveum`) plutôt que le compte root lorsque c'est possible.

---

## Conventions

### Commits (Conventional Commits)

```
feat(dns): ajout zone locale nexicloud.sio
fix(lb): correction du healthcheck HAProxy
test(db): vérification de la réplication maître/esclave
docs(rgpd): correspondance articles / mesures techniques
chore(repo): ajout gitleaks en pre-commit
```

Scopes recommandés : `repo`, `net`, `dns`, `ansible`, `corporate`, `lb`, `boutique`, `db`, `git`, `ci`, `staging`, `monitoring`, `backup`, `security`, `rgpd`, `docs`.

### Tags de phase

`phase-00-init`, `phase-01-network`, `phase-02-dns`… (voir `TASKS.md`).

### Arborescence du repo

```
.
├── CLAUDE.md
├── TASKS.md
├── README.md
├── .gitignore
├── .pre-commit-config.yaml
├── .github/workflows/lint.yml
├── infra/proxmox/          # scripts de création des CT (pct), plan de CTID
├── ansible/
│   ├── inventory/hosts.yml
│   ├── group_vars/
│   ├── roles/
│   └── playbooks/
├── docker/                 # docker-compose, Dockerfiles (staging, boutique)
├── tests/
│   ├── lib.sh              # fonctions communes (assert, log)
│   ├── phase-00.sh ... phase-11.sh
│   └── run_all.sh
├── backups/                # sauvegardes de config du host (ignorées sauf .gitkeep)
└── docs/
    ├── 00-audit.md
    ├── ip-plan.md
    ├── architecture.md     # schéma Mermaid
    ├── test-reports/
    ├── runbooks/
    ├── audit-securite.md
    ├── rgpd.md
    └── blocages.md
```

### Scripts de test

- Chaque script de test est écrit en `bash` avec `set -euo pipefail`, puis vérifié avec `shellcheck`.
- Il se termine avec **code 0 si tout est OK**, et un code différent de 0 sinon.
- Chaque vérification affiche `[PASS]` ou `[FAIL]` suivi d'une description lisible.
- Les tests sont **rejouables** et ne modifient rien, sauf les tests de bascule HA, qui remettent le système dans son état initial à la fin.

### Idempotence

Chaque playbook Ansible doit afficher `changed=0` lors d'une **seconde exécution**. C'est un critère d'acceptation implicite de toutes les tâches Ansible.

---

## Conventions de nommage des CT

| Plage CTID | Rôle |
|---|---|
| 100-109 | Infra de base (DNS, Ansible, CT de test) |
| 110-119 | Corporate (web + load-balancers) |
| 120-129 | Boutique (web + BDD) |
| 130-139 | Dev (Git, CI, staging) |
| 140-149 | Supervision et sauvegardes |

Nom d'hôte = rôle + numéro (ex. `corp-web-01`, `corp-lb-01`, `shop-db-master`). L'adresse IP suit le CTID sur le bridge interne (ex. CTID 111 → `10.10.10.111`). Tout est reporté dans `docs/ip-plan.md`.

---

## Style de travail

- Tu privilégies la **simplicité** : la solution la plus légère qui remplit le critère d'acceptation.
- Tu **documentes au fil de l'eau** : chaque service a une section dans `README.md` et un runbook dans `docs/runbooks/`.
- Tu **surveilles les ressources** du node (`free -h`, `pvesm status`). Si la RAM libre passe sous 15 %, tu t'arrêtes et tu proposes des alternatives plus légères.
- Tu rédiges la documentation **en français**. Le code et les commentaires dans le code peuvent être en anglais.
- En fin de session, tu mets à jour la section « État d'avancement » de `README.md`.
