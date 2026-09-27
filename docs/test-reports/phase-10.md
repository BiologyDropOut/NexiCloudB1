# Rapport de tests : Phase 10

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 10.1 HTTPS | 2026-09-27 | ✅ 23/23 PASS (1ʳᵉ tentative du test) | CA interne ECDSA P-384 avec contraintes de nom (`infra/proxmox/create_ca.sh`, clé dans le vault), certificats émis par Ansible pour les deux load-balancers. **`curl --cacert ca.pem https://www.nexicloud.sio` → 200, HTTP → 301**, via le port 443 du host (ouverture validée le 2026-09-27). Les 5 sites en HTTPS depuis `test-01` (certificat vérifié grâce à la CA installée sur tous les CT). HSTS et en-têtes de sécurité, `Server` masqué, TLS 1.0/1.1 refusés, TLS 1.2/1.3 acceptés, HTTP/2. Stats HAProxy en HTTPS. Plus aucun lien `http://` dans la boutique. `site.yml` : `changed=0` à la 2ᵉ exécution. **Non-régression** des phases 4 à 8, adaptées à HTTPS : toutes vertes, y compris le pipeline CI (clone et smoke test en HTTPS) |

## Incidents pendant la tâche 10.1

- `create_ca.sh`, 1ʳᵉ exécution : `ansible-vault` refuse les descripteurs non bloquants de l'environnement de l'agent. Le script s'est arrêté avant toute écriture (vault intact, vérifié). Corrections : redirection des entrées et sorties d'`ansible-vault`, et distinction explicite entre « vault illisible » et « clé absente », qui étaient confondus.
- `ansible-vault encrypt --output` réécrivait le vault en `0600` : le contrôleur (`nexiadmin`) ne pouvait plus le lire. Le mode `0644` a été rétabli (le fichier est chiffré), et le script installe désormais le fichier chiffré avec ce mode.
- Idempotence : la génération du CSR (en mémoire) était toujours marquée `changed`. Elle est maintenant déclarée sans changement, et le certificat n'est réémis que si le CSR diffère ou si l'expiration approche.
- Le fichier `.runner` du runner CI gardait l'URL `http://` de l'enregistrement. Or l'API en POST ne suit pas une redirection 301 : l'adresse y est maintenant tenue à jour par Ansible.
