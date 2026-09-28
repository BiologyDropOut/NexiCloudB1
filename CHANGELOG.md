# Changelog

## phase-00-init

### Fonctionnalités

- scripts NAT/port forwarding nftables corrigés et choix Debian 13 (`151690c`)
- utilisateur et token API Proxmox à droits limités (tâche 0.6) (`c2b6489`)

### Tests

- validation de la tâche 0.4 (gh authentifié) (`b76a8d7`)
- validation de la tâche 0.5 (`5bd774e`)

### Documentation

- audit du node Proxmox (tâche 0.1) (`7ecb6dd`)
- validation du template Debian 13 (`3f882ec`)

### Intégration continue

- workflow de lint GitHub Actions (tâche 0.5) (`e1cbe67`)

### Maintenance

- sauvegarde de la configuration réseau du host (tâche 0.2) (`85aa3c4`)
- installation de l'outillage du host (tâche 0.3) (`4b551a4`)
- arborescence, pre-commit et scripts de test communs (tâche 0.4) (`f2f29b8`)

### Autres

- Add CLAUDE.md with project tasks and phases (`f6e5d7f`)
- Create TASKS.md for PoC NexiCloud project (`d071228`)
- Revise CLAUDE.md for comprehensive DevOps instructions (`a1868b8`)

## phase-01-network

### Fonctionnalités

- script de création de vmbr1 et du NAT, non appliqué (tâche 1.2) (`0cdc5f0`)
- bridge vmbr1 10.10.10.1/24 et MASQUERADE appliqués (tâche 1.2) (`3982013`)
- création de CT via l'API et CT de test 100 (tâches 1.3 et 1.4) (`203fcad`)

### Documentation

- plan d'adressage 10.10.10.0\/24 (tâche 1.1) (`190a7f5`)

## phase-02-dns

### Fonctionnalités

- dns-01 Unbound, zone nexicloud.sio (tâche 2.1) (`ef3c9a3`)

## phase-03-ansible

### Fonctionnalités

- vue Unbound pour le réseau maison et redirection du port 53 (`0d2223e`)
- contrôleur ansible-01 et rôle common (tâches 3.1 et 3.2) (`1d76429`)
- rôle unbound, reprise de la configuration DNS (tâche 3.3) (`c47e410`)

### Documentation

- configuration Pi-hole v6 pour la zone nexicloud.sio (`f55f6e8`)

## phase-04-corporate

### Fonctionnalités

- 3 backends Nginx et 2 LB HAProxy+Keepalived, VIP 10.10.10.110 (tâches 4.1 et 4.2) (`4f1e68c`)
- scale-out corp-web-04 via l'API Proxmox (tâche 4.3) (`dd665ea`)

### Intégration continue

- mot de passe vault factice pour ansible-lint (`dc115b7`)

## phase-05-boutique

### Fonctionnalités

- MariaDB GTID maître/esclave et frontaux WooCommerce (tâches 5.1 et 5.2) (`0e47350`)

## phase-06-git

### Fonctionnalités

- Gitea sur git-01 derrière HAProxy, dépôt shop-theme-plugins (tâches 6.1 et 6.2) (`21aa7c8`)

### Tests

- valeur attendue de git lue dans le plan d'adressage (`aac3045`)

## phase-07-ci

### Fonctionnalités

- staging Docker et pipeline Gitea Actions (tâches 7.1 et 7.2) (`4110e29`)

### Documentation

- rapport phase 7, alignement de hadolint (`5a4c060`)

### Intégration continue

- hadolint 2.15.1 vérifié par empreinte dans le workflow GitHub (`284d27d`)

## phase-08-monitoring

### Fonctionnalités

- Prometheus, Alertmanager, blackbox et Grafana (tâche 8.1) (`1b801a4`)

### Tests

- idempotence mesurée sur la seconde exécution de site.yml (`e12f737`)

### Documentation

- rapport phase 8, correction de la CI ansible-lint (`e691728`)

### Intégration continue

- collections Ansible installées dans ~/.ansible/collections (`b8a07cf`)
- community.mysql épinglé en 3.x, comme sur le contrôleur (`dd871cd`)

## phase-09-backup

### Fonctionnalités

- vzdump, dumps MariaDB, binlogs et uploads sur disque dédié (tâches 9.1 et 9.2) (`7e5d7ad`)

### Tests

- non-régression complète verte, phases 0 à 9 (`f57114f`)

## phase-10-security

### Fonctionnalités

- HTTPS sur HAProxy avec une CA interne (tâche 10.1) (`f2bcd10`)
- limitation de débit HAProxy et fail2ban (tâche 10.2) (`0a7b9f9`)
- audit nmap/lynis et correction des points critiques (tâche 10.4) (`a5ae061`)

### Corrections

- réplication et sauvegardes résistantes à une coupure du node (`080b178`)

### Tests

- montée en charge du site Corporate, avant et après scale-out (tâche 10.3) (`9a64377`)
- phase 0 attend la fin du workflow de lint juste après un push (`d712fb6`)

### Documentation

- DNS récursif conservé (A12), non-régression verte (`9a3b582`)

### Intégration continue

- collection community.crypto déclarée dans requirements.yml (`f1d4689`)

## phase-11-docs

### Documentation

- RGPD, architecture, README final, runbooks et déploiement en une commande (phase 11) (`9afa251`)

## Phase 12 : reproductibilité et release

### Corrections

- deploy.sh prêt pour une reconstruction depuis zéro (préparation 12.1) (`a488a11`)
- reconstruction depuis zéro validée, run_all vert (tâche 12.1) (`9b4a085`)
