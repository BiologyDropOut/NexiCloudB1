# NexiCloud : PoC d'infrastructure

Proof of Concept de la nouvelle infrastructure de **NexiCloud**, réalisé par **ArchiSIO** sur un node Proxmox VE unique. Tout le PoC est décrit en code dans ce dépôt.

- Instructions de l'agent : [`CLAUDE.md`](CLAUDE.md)
- Tâches et critères d'acceptation : [`TASKS.md`](TASKS.md)
- Audit du node : [`docs/00-audit.md`](docs/00-audit.md)

## Prérequis

Node Proxmox VE 9, puis installation de l'outillage :

```bash
infra/proxmox/install_tools.sh
pre-commit install
```

## Tests

```bash
tests/run_all.sh        # toutes les phases
tests/phase-00.sh       # une phase
```

## État d'avancement

| Phase | État |
|---|---|
| 0 : Initialisation | ✅ terminée (tag `phase-00-init`) |
| 1 : Réseau | ✅ terminée (tag `phase-01-network`) |
| 2 à 12 | ⬜ à faire |
