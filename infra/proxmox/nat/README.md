# NAT et port forwarding du host

Scripts repris du dépôt [`BiologyDropOut/PMX_Scripts`](https://github.com/BiologyDropOut/PMX_Scripts) et corrigés pour le PoC. Ils seront utilisés en tâche 1.2 (⚠️ validation humaine avant application).

| Script | Rôle |
|---|---|
| `nft-portfw.sh` | MASQUERADE des réseaux internes et règles DNAT (redirections de ports du host vers les CT) |
| `nft-dedup.sh` | Détection des doublons de ports et des conflits avec les services du host (lecture seule par défaut) |

## Utilisation prévue (tâche 1.2)

```bash
export PORTFW_WAN_IF=vmbr0 PORTFW_LAN_NETS=10.10.10.0/24
./nft-portfw.sh setup                       # génère /etc/nft-portfw.nft et nft-portfw.service
./nft-portfw.sh add tcp 10.10.10.110 80     # port hôte calculé automatiquement
./nft-portfw.sh check                       # vérifie sans appliquer (nft -c)
./nft-portfw.sh apply                       # charge la table « ip portfw » et active le service
./nft-dedup.sh --check-system
```

Toutes les commandes qui modifient quelque chose acceptent `-y` pour un usage non interactif (Ansible, scripts).

## Problèmes corrigés dans `nft-portfw.sh`

| # | Gravité | Problème de l'original | Correction |
|---|---|---|---|
| 1 | 🔴 Critique | `flush ruleset` en tête de `/etc/nftables.conf` : à chaque `apply`, **toutes** les tables nftables sont effacées, y compris celles de `proxmox-firewall` (actif sur ce node). Contraire à la règle « ne jamais remplacer le firewall existant » de `CLAUDE.md` | Le script ne gère plus que sa table `ip portfw`, avec l'idiome idempotent `table … ; delete table … ; table … { }` |
| 2 | 🔴 Critique | `masquerade` sans condition : tout le trafic routé est NATé, y compris le trafic entrant redirigé vers les CT. Les CT voient alors l'IP du host à la place de celle du client, ce qui casse fail2ban (tâche 10.2), les logs HAProxy/Nginx et le rate-limiting | `ip saddr <réseaux internes> oifname "vmbr0" masquerade` |
| 3 | 🔴 Critique | Règles DNAT sans condition sur la destination (`tcp dport X dnat …`) : une connexion **sortante** d'un CT vers n'importe quel serveur d'Internet sur le port X est détournée vers un autre CT | Les DNAT sont dans une chaîne `portfw`, appelée seulement si `fib daddr type local` (paquet destiné au host), et jamais pour `127.0.0.0/8`, pour ne pas détourner un éventuel résolveur local du host lorsque le port 53 est redirigé |
| 4 | 🟠 Majeur | Règles non persistantes : `nftables.service` est désactivé, et s'il était activé, son `ExecStop` exécute `nft flush ruleset` (même problème que le n° 1) | Service dédié `nft-portfw.service` dont l'arrêt ne supprime que la table `ip portfw`. `apply` l'active |
| 5 | 🟠 Majeur | Redirection inopérante depuis le host lui-même (le trafic local ne passe pas par `prerouting`) et depuis un CT vers l'IP publique (pas de hairpin). Le test 1.4 exige une redirection testable depuis le host | Chaîne NAT `output` et règle de hairpin NAT (`ct status dnat masquerade` entre réseaux internes) |
| 6 | 🟠 Majeur | `add` et `remove` demandent une confirmation avec `read` : sans terminal (Ansible, agent), le script échoue ou bloque | Option `-y` / `PORTFW_ASSUME_YES=1`, et erreur explicite sans terminal |
| 7 | 🟡 Mineur | Un port hôte manuel déjà écouté par le host (22, 8006…) est accepté : le DNAT rend alors SSH ou l'interface Proxmox injoignables | Refus si le port est écouté (`ss`), vérifié aussi pour les ports calculés |
| 8 | 🟡 Mineur | `10.10.10.08` : `08` provoque une erreur bash (base octale) et nft refuse l'IP | Octets lus en base 10 (`10#`) et IP normalisée |
| 9 | 🟡 Mineur | `setup` écrase `/etc/nftables.conf.bak` à chaque exécution : la sauvegarde d'origine est perdue (c'est déjà le cas sur ce node) | Sauvegarde datée |
| 10 | 🟡 Mineur | En remplaçant une règle, l'ancien port reste compté comme alloué : le recalcul donne un autre port | L'ancienne règle est retirée avant le recalcul |
| 11 | ⚪ Style | Warnings shellcheck (SC2012 `ls` au lieu de `find`) | Corrigé, shellcheck propre |

La table `inet filter` de l'original (toutes les politiques à `accept`, aucun filtrage réel) a été retirée. Le filtrage relève de la phase 10.

Validation : en bac à sable, `nft -c` (vérification par le noyau sans application) accepte la configuration générée, ruleset du host inchangé.

## Problèmes corrigés dans `nft-dedup.sh`

- Il ne reconnaissait que l'ancien format `ip nat prerouting` : il accepte maintenant les deux formats.
- `--fix` sans terminal bloquait sur `read` : l'erreur est maintenant explicite, et `--yes` est proposé.
- La détection des conflits avec les services du host faisait un `grep` sur toute la ligne `ss`, ce qui donnait des faux positifs sur les adresses distantes. Elle utilise maintenant la colonne locale.
- `CONF_DIR` est configurable (`PORTFW_CONF_DIR`), et les warnings shellcheck (`ls`, variable inutilisée) sont corrigés.

## Scripts non repris

### `NatRules/mynatrules.sh`

Il est remplacé par `nft-portfw.sh`. Il n'est pas utilisable pour ce PoC :

- **Calcul de port invalide pour notre plan** : le port externe est `<3e octet><2 chiffres du port><2 chiffres du 4e octet>`. Pour `10.10.10.111:80`, cela donne `108011`, au-delà de 65535. Dès que le 3e octet dépasse 6, le calcul est impossible.
- **Collisions** : `.111` et `.211` donnent le même suffixe `11`, et deux services dont le port se termine par les mêmes 2 chiffres (8080 et 80) se percutent.
- `reset` et `setup-internet` exécutent `nft flush ruleset` et `nft flush chain` (même problème que le n° 1 ci-dessus), et `save_nft_config` écrase `/etc/nftables.conf` avec **tout** le ruleset.
- Les règles `add-ct` n'ont pas de condition sur la destination (même problème que le n° 3).
- `source` d'un fichier de config généré, et variables non quotées.

### `pctCreate/pct-create.sh`

Il n'est pas fonctionnel. Il sera remplacé par `infra/proxmox/create_ct.sh` (tâche 1.3) :

- `$ctid`, `$ip_suffix` et `$image` ne sont jamais définis, et `ctstart` est lu mais pas utilisé : tous les CT auraient le même ID vide.
- Des lignes vides après le `\` de `pct create` coupent la commande : `pct create` s'exécute sans options, puis `--hostname` est interprété comme une commande.
- Le réseau est codé en dur (`192.168.1.x/24`), `nesting=1` est imposé à tous les CT, et aucune clé SSH n'est injectée.
- Il est interactif (`read`), donc impossible à automatiser.
