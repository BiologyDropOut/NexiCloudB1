# Runbook : HTTPS et autorité de certification interne

## Principe

```
navigateur ──HTTPS──► 192.168.1.222:443 ─DNAT─► VIP 10.10.10.110:443 (HAProxy, terminaison TLS)
                                                    │ HTTP + X-Forwarded-Proto: https
                                                    ▼
                                      backends (Nginx, WordPress, Gitea, Grafana, staging)
```

- `.sio` est un TLD fictif : aucune autorité publique (Let's Encrypt) ne peut émettre de certificat pour `nexicloud.sio`. Le PoC a donc sa propre **autorité de certification interne** : « NexiCloud Internal Root CA », en ECDSA P-384, valable 10 ans.
- **Écart à `TASKS.md`** (qui propose `step-ca` ou `mkcert`) : la CA est créée une fois par `infra/proxmox/create_ca.sh` (OpenSSL), et les certificats sont émis par Ansible (`community.crypto`, fournisseur `ownca`). HAProxy est le seul point de terminaison TLS, et un serveur `step-ca` (ACME) consommerait de la RAM sans rien apporter au PoC. `mkcert` est prévu pour un poste de développement, pas pour une infrastructure gérée par Ansible.
- **Contraintes de nom** (extension critique) : la CA ne peut signer que `nexicloud.sio`, `*.nexicloud.sio`, `10.10.10.0/24` et `192.168.1.222`. Même si sa clé fuitait, elle ne permettrait pas d'usurper un autre site. C'est ce qui rend acceptable son import dans un navigateur.

| Élément | Emplacement |
|---|---|
| Certificat de la CA (public) | `ansible/pki/nexicloud-ca.pem`, installé sur tous les CT (rôle `common`, `/usr/local/share/ca-certificates/`) et sur le host |
| Clé de la CA | `vault_pki_ca_key` dans `ansible/group_vars/all/vault.yml` (chiffré). Elle n'est déchiffrée qu'en mémoire, sur `ansible-01`, au moment de signer |
| Clé du serveur | Générée sur chaque load-balancer (`/etc/haproxy/certs/nexicloud.pem.key`, ECDSA P-256, `0640 root:haproxy`), elle ne quitte jamais la machine |
| Certificat du serveur | `/etc/haproxy/certs/nexicloud.pem`, valable 397 jours, **renouvelé automatiquement** par le playbook s'il expire dans moins de 30 jours |
| Noms couverts | `www`, `boutique`, `git`, `staging`, `monitor`, `corp-vip` (`.nexicloud.sio`), `nexicloud.sio`, IP `10.10.10.110`, `192.168.1.222` et l'IP du load-balancer |

## Réglages HAProxy (`roles/haproxy/templates/haproxy.cfg.j2`)

- HTTP (port 80) : **redirection 301** vers HTTPS pour tous les sites.
- TLS 1.2 minimum, suites AEAD uniquement (AES-GCM, ChaCha20), pas de tickets de session, HTTP/2 par ALPN.
- En-têtes ajoutés : `Strict-Transport-Security: max-age=31536000; includeSubDomains`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy: strict-origin-when-cross-origin`. Les en-têtes `Server` et `X-Powered-By` sont retirés.
- `X-Forwarded-Proto: https` est transmis aux backends. WordPress, Gitea (`ROOT_URL`), Grafana (`root_url`) et le staging génèrent ainsi des liens en `https://`.
- La page de stats (port 8404, host 12256) est aussi en HTTPS, puisqu'elle utilise une authentification basique.

Le HSTS a une conséquence : un navigateur qui a vu le site en HTTPS refusera ensuite le HTTP et les certificats non reconnus pendant un an. C'est voulu en production. Pour une démonstration sur un nouveau poste, importer la CA d'abord.

## Faire confiance à la CA

```bash
# Poste Linux
sudo cp nexicloud-ca.pem /usr/local/share/ca-certificates/nexicloud-ca.crt && sudo update-ca-certificates
# Ponctuellement
curl --cacert ansible/pki/nexicloud-ca.pem https://www.nexicloud.sio/
```

Firefox et Chrome : Paramètres, Certificats, Autorités, Importer `nexicloud-ca.pem` (« identifier des sites web »). Windows : double-clic, magasin « Autorités de certification racines de confiance ».

## Opérations

```bash
# Vérifier (acceptation 10.1)
tests/phase-10.sh
echo | openssl s_client -connect 10.10.10.110:443 -servername www.nexicloud.sio 2>/dev/null | openssl x509 -noout -subject -enddate -ext subjectAltName

# Ajouter un nom (nouvelle boutique) : l'ajouter à haproxy_tls_names, puis
infra/proxmox/ansible.sh ansible-playbook playbooks/corporate.yml --limit corp_lb
# (la demande de certificat change, donc le certificat est réémis sur les deux load-balancers)

# Forcer le renouvellement : supprimer le certificat, puis relancer le playbook
pct exec 115 -- rm /etc/haproxy/certs/nexicloud.pem
```

**Compromission de la clé de la CA** : générer une nouvelle CA (supprimer `vault_pki_ca_key` et `ansible/pki/nexicloud-ca.pem`, relancer `create_ca.sh`), puis `site.yml` (confiance et certificats), et redistribuer le certificat de la CA aux postes. Les contraintes de nom limitent l'impact à `nexicloud.sio`.
