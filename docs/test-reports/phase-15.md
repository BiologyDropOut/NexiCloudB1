# Rapport de tests : Phase 15 (schéma de l'infrastructure)

| Tâche | Date | Résultat | Détail |
|---|---|---|---|
| 15.1 Page du schéma | 2026-12-09 | ✅ `tests/phase-15.sh` section 15.1 (18/18), `changed=0` à la 2ᵉ exécution (`corporate.yml --limit corp_lb`, `site.yml --limit dns`), `pre-commit` propre | `https://infra.nexicloud.sio` servie par HAProxy (`http-request return`, 2 fichiers < 15 000 octets), LAN + interne (403 sinon), Basic auth (`userlist`, hash SHA-512 calculé sur les LB). DNS interne et vue maison, SAN du certificat. Aucun nouveau CT ni port. Snapshots `pre-15-1` de 101, 115 et 116 |
| 15.2 Identifiants dans Passbolt | 2026-12-09 | ✅ section 15.2 (5/5), `passbolt_sync.yml` `changed=0` à la 2ᵉ exécution | Secret « Schéma de l'infrastructure Proxmox » (utilisateur `RootPaul2`, URL), identique au vault, l'administrateur en est propriétaire. Runbook `docs/runbooks/schema-infra.md` |
| Non-régression | 2026-12-09 | ✅ `tests/run_all.sh` entièrement vert (phases 0 à 15, 484 contrôles) | |

## Incidents et corrections

- **Vault écrasé (corrigé immédiatement).** La 1ʳᵉ tentative d'ajout au vault passait par un tube `ansible-vault view | … | ansible-vault encrypt`. Elle a produit un fichier tronqué (355 octets). Le vault a été restauré depuis une copie faite juste avant (identique à Git, 19 variables), puis modifié via un fichier temporaire en mémoire (`/dev/shm`, détruit avec `shred`). La 2ᵉ tentative a réussi, avec un contrôle du nombre de variables avant installation.
- **Secrets absents du compte de l'administrateur.** `passbolt_sync.yml` partageait avec `paulrousseliere@orange.fr`, alors que l'administrateur utilise `nouvelle.adresse@exemple2.com`. Les 2 nouveaux secrets ont été partagés avec ce compte. À sa demande, `passbolt_admin` pointe maintenant vers ce compte, et les tests 13 et 15 lisent l'adresse depuis les variables Ansible.
- **Connexion impossible à la page (4 × 401 depuis 192.168.1.215).** Le hash HAProxy, rangé dans le vault, avait été importé dans Passbolt comme une 2ᵉ fiche « RootPaul2 », source de confusion. Corrections : nouveau mot de passe selon les règles du générateur de Passbolt (18 caractères, 4 classes, sans caractères ambigus), hash calculé sur les load-balancers (`openssl passwd -6`, sel fixe) et plus stocké dans le vault, fiche « hash » supprimée de Passbolt.
- **Test fragile.** Le mot de passe était lu par `awk`, ce qui le cassait dès qu'il contenait des apostrophes. Le test lit maintenant le vault en YAML et transmet le mot de passe par l'environnement ou par `curl -K`.
- Non-régression interrompue 2 fois volontairement, pour appliquer ces corrections, puis relancée en entier.

## Sortie de `tests/phase-15.sh`

```
== 15.1 Page du schéma de l'infrastructure ==
[PASS] password in the vault (vault_infra_map_password)
[PASS] page without password: 401 (from test-01, TLS verified)
[PASS] wrong password: 401
[PASS] https://infra.nexicloud.sio/ with the password: 200
[PASS] https://infra.nexicloud.sio/app.js with the password: 200
[PASS] page served is the infrastructure map
[PASS] any other path: 404
[PASS] HTTP redirected to HTTPS (301)
[PASS] HSTS and Cache-Control: no-store
[PASS] through the host port 443 (home LAN path): 200
[PASS] refused from other networks (Tailscale: 403, even with the password)
[PASS] CT 115: no clear password in haproxy.cfg (SHA-512 hash)
[PASS] CT 116: no clear password in haproxy.cfg (SHA-512 hash)
[PASS] DNS: infra.nexicloud.sio = 10.10.10.110 (internal), 192.168.1.222 (home view)
[PASS] TLS certificate covers infra.nexicloud.sio
[PASS] every CT of cts.list is on the map
[PASS] index.html fits in one HAProxy buffer (4116 bytes < 15000)
[PASS] app.js fits in one HAProxy buffer (11980 bytes < 15000)
== 15.2 Identifiants dans Passbolt ==
[PASS] one Passbolt secret « Schéma de l'infrastructure Proxmox »
[PASS] username RootPaul2 and URL https://infra.nexicloud.sio
[PASS] decrypted password = vault_infra_map_password
[PASS] shared with the administrator (owner)
[PASS] runbook docs/runbooks/schema-infra.md
All checks passed
```
