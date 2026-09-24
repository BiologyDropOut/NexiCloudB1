#!/usr/bin/env bash
#===============================================================================
#  nft-portfw.sh — Gestionnaire de NAT et de port forwarding nftables
#
#  Version corrigée pour le PoC NexiCloud (source : BiologyDropOut/PMX_Scripts).
#
#  Principes :
#    - Le script ne gère QUE sa propre table nftables (`ip portfw`). Il ne fait
#      jamais de `flush ruleset` : les règles existantes (Tailscale,
#      proxmox-firewall, règles du professeur) ne sont pas touchées.
#    - La configuration est chargée par un service systemd dédié
#      (`nft-portfw.service`) et non par `nftables.service`, dont l'arrêt
#      exécute `nft flush ruleset`.
#    - Le MASQUERADE est limité aux réseaux internes sortant par le WAN.
#    - Le DNAT ne s'applique qu'au trafic destiné au host lui-même
#      (`fib daddr type local`, hors loopback), et fonctionne aussi depuis le host (chaîne
#      output) et depuis un CT vers l'IP publique (hairpin NAT).
#
#  Usage :
#    nft-portfw.sh [-y] setup                      — Initialise la configuration
#    nft-portfw.sh [-y] add <proto> <dest_ip> <dest_port> [host_port]
#    nft-portfw.sh [-y] remove <proto> <dest_ip> <dest_port>
#    nft-portfw.sh list                            — Liste les règles configurées
#    nft-portfw.sh apply                           — Charge la configuration
#    nft-portfw.sh check                           — Vérifie la syntaxe sans appliquer
#    nft-portfw.sh status                          — Affiche l'état
#
#  Variables d'environnement (valeurs par défaut entre crochets) :
#    PORTFW_WAN_IF        interface de sortie Internet            [vmbr0]
#    PORTFW_LAN_NETS      réseaux internes à NATer, séparés par , [10.10.10.0/24]
#    PORTFW_CONF_DIR      répertoire des règles DNAT              [/etc/nftables.conf.d]
#    PORTFW_MAIN_CONF     fichier principal                       [/etc/nft-portfw.nft]
#    PORTFW_SYSTEMD_UNIT  unité systemd       [/etc/systemd/system/nft-portfw.service]
#    PORTFW_SYSCTL_FILE   fichier sysctl      [/etc/sysctl.d/99-nft-portfw.conf]
#    PORTFW_ASSUME_YES=1  équivalent de -y (pas de question interactive)
#===============================================================================

set -euo pipefail

# ── Configuration ─────────────────────────────────────────────────────────────
WAN_IF="${PORTFW_WAN_IF:-vmbr0}"
LAN_NETS="${PORTFW_LAN_NETS:-10.10.10.0/24}"
CONF_DIR="${PORTFW_CONF_DIR:-/etc/nftables.conf.d}"
MAIN_CONF="${PORTFW_MAIN_CONF:-/etc/nft-portfw.nft}"
SYSTEMD_UNIT="${PORTFW_SYSTEMD_UNIT:-/etc/systemd/system/nft-portfw.service}"
SYSCTL_FILE="${PORTFW_SYSCTL_FILE:-/etc/sysctl.d/99-nft-portfw.conf}"
NFT_TABLE="portfw"
ASSUME_YES="${PORTFW_ASSUME_YES:-0}"

# Plage de ports pour le calcul automatique
# On évite : 0-1023 (well-known), 32768-60999 (éphémères Linux)
PORT_RANGE_START=10000
PORT_RANGE_END=32767
PORT_RANGE_SIZE=$(( PORT_RANGE_END - PORT_RANGE_START + 1 ))

# Format d'une règle générée (utilisé aussi par nft-dedup.sh)
RULE_REGEX='^add rule ip portfw portfw (tcp|udp) dport ([0-9]+) dnat to ([0-9.]+):([0-9]+)$'

# Couleurs pour l'affichage
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# ── Fonctions utilitaires ─────────────────────────────────────────────────────

log_info()    { echo -e "${GREEN}[INFO]${NC} $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error()   { echo -e "${RED}[ERREUR]${NC} $*" >&2; }
log_success() { echo -e "${GREEN}[OK]${NC} $*"; }

check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "Ce script doit être exécuté en tant que root (sudo)."
        exit 1
    fi
}

# confirm "question" : renvoie 0 si l'utilisateur accepte (ou si -y).
confirm() {
    local answer
    if [[ "$ASSUME_YES" == "1" ]]; then
        return 0
    fi
    if [[ ! -t 0 ]]; then
        log_error "Confirmation requise mais pas de terminal : relancez avec -y."
        exit 1
    fi
    echo -n "  $1 [o/N] : "
    read -r answer
    [[ "${answer,,}" == "o" || "${answer,,}" == "oui" ]]
}

rule_files() {
    find "$CONF_DIR" -maxdepth 1 -type f -name '*.nft' 2>/dev/null | sort
}

# validate_ip <ip> : quitte si invalide, sinon affiche l'IP normalisée
# (« 10.10.10.08 » → « 10.10.10.8 », forme attendue par nft).
validate_ip() {
    local ip="$1" octet normalized=()
    if ! [[ "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        log_error "Adresse IP invalide : $ip"
        exit 1
    fi
    IFS='.' read -ra octets <<< "$ip"
    for octet in "${octets[@]}"; do
        # 10# : évite l'interprétation octale de « 08 » ou « 09 »
        if (( 10#$octet > 255 )); then
            log_error "Octet hors plage dans l'IP : $ip (octet=$octet)"
            exit 1
        fi
        normalized+=("$(( 10#$octet ))")
    done
    (IFS='.'; echo "${normalized[*]}")
}

validate_cidr() {
    local cidr="$1"
    if ! [[ "$cidr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]]; then
        log_error "Réseau CIDR invalide : $cidr"
        exit 1
    fi
    validate_ip "${cidr%/*}" >/dev/null
}

validate_port() {
    local port="$1"
    local label="${2:-port}"
    if ! [[ "$port" =~ ^[0-9]{1,5}$ ]] || (( 10#$port < 1 || 10#$port > 65535 )); then
        log_error "$label invalide : $port (doit être entre 1 et 65535)"
        exit 1
    fi
}

validate_proto() {
    local proto="${1,,}"
    if [[ "$proto" != "tcp" && "$proto" != "udp" ]]; then
        log_error "Protocole invalide : $1 (tcp ou udp attendu)"
        exit 1
    fi
    echo "$proto"
}

# Ensemble nft des réseaux internes : « { 10.10.10.0/24, 10.20.0.0/16 } »
lan_set() {
    local nets=() net
    IFS=',' read -ra nets <<< "${LAN_NETS// /}"
    for net in "${nets[@]}"; do
        validate_cidr "$net"
    done
    local joined
    joined=$(IFS=','; echo "${nets[*]}")
    echo "{ ${joined//,/, } }"
}

# ── Calcul automatique du port hôte ──────────────────────────────────────────
#
# Hash déterministe de IP + port destination, ramené dans la plage autorisée.
# En cas de collision (règle existante ou port écouté par le host), on
# incrémente avec retour au début de plage.

calc_host_port() {
    local dest_ip="$1" dest_port="$2" proto="$3"

    local octets
    IFS='.' read -ra octets <<< "$dest_ip"
    local hash_val=$(( ((10#${octets[0]} * 251 + 10#${octets[1]}) * 251 + 10#${octets[2]}) * 251 + 10#${octets[3]} ))
    hash_val=$(( (hash_val * 251 + 10#$dest_port) % PORT_RANGE_SIZE ))

    local candidate=$(( PORT_RANGE_START + hash_val ))
    local tries=0

    while is_port_allocated "$candidate" "$proto" || is_port_listening "$candidate" "$proto"; do
        candidate=$(( candidate + 1 ))
        (( candidate > PORT_RANGE_END )) && candidate=$PORT_RANGE_START
        tries=$(( tries + 1 ))
        if (( tries >= PORT_RANGE_SIZE )); then
            log_error "Aucun port disponible dans la plage ${PORT_RANGE_START}-${PORT_RANGE_END} pour $proto"
            exit 1
        fi
    done

    echo "$candidate"
}

# Le port est-il déjà utilisé par une règle DNAT configurée ?
is_port_allocated() {
    local port="$1" proto="$2" files=()
    mapfile -t files < <(rule_files)
    (( ${#files[@]} > 0 )) || return 1
    grep -qE " ${proto} dport ${port} " "${files[@]}"
}

# Le port est-il écouté par un service du host (sshd, pveproxy…) ?
# Un DNAT sur ce port rendrait le service injoignable.
is_port_listening() {
    local port="$1" proto="$2" flag="-tlnH"
    [[ "$proto" == "udp" ]] && flag="-ulnH"
    ss "$flag" 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${port}\$"
}

rule_filename() {
    local proto="$1" dest_ip="$2" dest_port="$3"
    echo "${CONF_DIR}/portfw_${proto}_${dest_ip//./-}_${dest_port}.nft"
}

# ── Génération du fichier principal ──────────────────────────────────────────

write_main_conf() {
    local lan
    lan=$(lan_set)
    cat > "$MAIN_CONF" <<NFTCONF
#!/usr/sbin/nft -f
# ─────────────────────────────────────────────────────────────────────────────
# NAT et port forwarding — généré par nft-portfw.sh, ne pas éditer à la main.
# Ce fichier ne touche QUE la table « ip ${NFT_TABLE} » : les autres règles du
# host (Tailscale, proxmox-firewall, règles existantes) sont conservées.
# ─────────────────────────────────────────────────────────────────────────────

# Idiome idempotent : créer (si absente) puis supprimer la table, et la recréer.
table ip ${NFT_TABLE}
delete table ip ${NFT_TABLE}

table ip ${NFT_TABLE} {
    # Règles DNAT, ajoutées par les fichiers de ${CONF_DIR}/
    chain portfw {
    }

    # Trafic entrant (WAN, Tailscale, CT) destiné à une IP du host
    chain prerouting {
        type nat hook prerouting priority dstnat; policy accept;
        fib daddr type local ip daddr != 127.0.0.0/8 jump portfw
    }

    # Trafic émis par le host lui-même vers l'une de ses IP (tests depuis le host)
    chain output {
        type nat hook output priority -100; policy accept;
        fib daddr type local ip daddr != 127.0.0.0/8 jump portfw
    }

    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        # Accès Internet des CT, uniquement vers le WAN
        ip saddr ${lan} oifname "${WAN_IF}" masquerade
        # Hairpin NAT : un CT qui joint un autre CT via l'IP publique du host
        ip saddr ${lan} ip daddr ${lan} ct status dnat masquerade
    }
}

include "${CONF_DIR}/*.nft"
NFTCONF
    chmod 644 "$MAIN_CONF"
}

# ── Commande : setup ─────────────────────────────────────────────────────────

cmd_setup() {
    check_root
    log_info "Initialisation (WAN=${WAN_IF}, réseaux internes=${LAN_NETS})..."

    if [[ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" != "1" ]] || [[ ! -f "$SYSCTL_FILE" ]]; then
        echo "net.ipv4.ip_forward=1" > "$SYSCTL_FILE"
        sysctl -q -w net.ipv4.ip_forward=1
        log_success "IP forwarding activé et persistant ($SYSCTL_FILE)."
    else
        log_info "IP forwarding déjà activé."
    fi

    mkdir -p "$CONF_DIR"
    chmod 755 "$CONF_DIR"

    if [[ -f "$MAIN_CONF" ]]; then
        local backup
        backup="${MAIN_CONF}.$(date +%Y%m%d-%H%M%S).bak"
        cp "$MAIN_CONF" "$backup"
        log_info "Backup de $MAIN_CONF → $backup"
    fi
    write_main_conf
    log_success "Configuration $MAIN_CONF générée."

    cat > "${CONF_DIR}/README" <<EOF
# ${CONF_DIR}/
#
# Fichiers .nft de port forwarding, inclus par ${MAIN_CONF}.
# Générés par nft-portfw.sh, au format :
#   portfw_<proto>_<ip>_<port>.nft
#   add rule ip ${NFT_TABLE} portfw <proto> dport <port_hôte> dnat to <ip>:<port>
EOF

    cat > "$SYSTEMD_UNIT" <<EOF
[Unit]
Description=NAT et port forwarding (nft-portfw.sh)
Wants=network-pre.target
Before=network-pre.target
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f ${MAIN_CONF}
ExecReload=/usr/sbin/nft -f ${MAIN_CONF}
# Ne supprime que la table de ce script (pas de « flush ruleset »)
ExecStop=-/usr/sbin/nft delete table ip ${NFT_TABLE}

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    log_success "Service systemd nft-portfw.service installé (non démarré)."

    echo ""
    log_info "Prochaines étapes :"
    echo "  1. Ajouter des règles :  $0 add tcp 10.10.10.111 80"
    echo "  2. Appliquer :           $0 apply"
}

# ── Commande : add ───────────────────────────────────────────────────────────

cmd_add() {
    check_root

    if [[ $# -lt 3 ]]; then
        log_error "Usage : $0 add <proto> <dest_ip> <dest_port> [host_port]"
        exit 1
    fi

    local proto dest_ip="$2" dest_port="$3" host_port rule_file
    proto=$(validate_proto "$1")
    dest_ip=$(validate_ip "$dest_ip")
    validate_port "$dest_port" "Port destination"
    dest_port=$(( 10#$dest_port ))

    if [[ ! -d "$CONF_DIR" ]]; then
        log_error "$CONF_DIR n'existe pas. Lancez d'abord : $0 setup"
        exit 1
    fi

    rule_file=$(rule_filename "$proto" "$dest_ip" "$dest_port")
    if [[ -f "$rule_file" ]]; then
        log_warn "Une règle existe déjà pour $proto $dest_ip:$dest_port :"
        grep '^add rule' "$rule_file" | sed 's/^/    /'
        if ! confirm "Remplacer ?"; then
            log_info "Annulé."
            exit 0
        fi
        # Libère le port de l'ancienne règle avant de recalculer
        rm -f "$rule_file"
    fi

    if [[ $# -ge 4 ]]; then
        host_port="$4"
        validate_port "$host_port" "Port hôte"
        host_port=$(( 10#$host_port ))
        if is_port_allocated "$host_port" "$proto"; then
            log_error "Le port hôte $host_port ($proto) est déjà alloué ! Voir : $0 list"
            exit 1
        fi
        if is_port_listening "$host_port" "$proto"; then
            log_error "Le port hôte $host_port ($proto) est écouté par un service du host : le DNAT le rendrait injoignable."
            exit 1
        fi
    else
        host_port=$(calc_host_port "$dest_ip" "$dest_port" "$proto")
        log_info "Port hôte calculé automatiquement : ${BOLD}${host_port}${NC}"
    fi

    cat > "$rule_file" <<EOF
# Port forwarding : $proto :$host_port → $dest_ip:$dest_port
# Généré le $(date '+%Y-%m-%d %H:%M:%S') par nft-portfw.sh
add rule ip ${NFT_TABLE} portfw $proto dport $host_port dnat to $dest_ip:$dest_port
EOF
    chmod 644 "$rule_file"

    log_success "Règle ajoutée : ${BOLD}$proto :$host_port → $dest_ip:$dest_port${NC}"
    log_info "N'oubliez pas d'appliquer : $0 apply"
}

# ── Commande : remove ────────────────────────────────────────────────────────

cmd_remove() {
    check_root

    if [[ $# -lt 3 ]]; then
        log_error "Usage : $0 remove <proto> <dest_ip> <dest_port>"
        exit 1
    fi

    local proto dest_ip="$2" dest_port="$3" rule_file
    proto=$(validate_proto "$1")
    dest_ip=$(validate_ip "$dest_ip")
    validate_port "$dest_port" "Port destination"
    dest_port=$(( 10#$dest_port ))

    rule_file=$(rule_filename "$proto" "$dest_ip" "$dest_port")
    if [[ ! -f "$rule_file" ]]; then
        log_error "Aucune règle trouvée pour $proto $dest_ip:$dest_port ($rule_file)"
        exit 1
    fi

    echo "  Règle à supprimer :"
    grep '^add rule' "$rule_file" | sed 's/^/    /'
    if ! confirm "Confirmer la suppression ?"; then
        log_info "Annulé."
        exit 0
    fi

    rm -f "$rule_file"
    log_success "Règle supprimée : $proto $dest_ip:$dest_port"
    log_info "N'oubliez pas d'appliquer : $0 apply"
}

# ── Commande : list ──────────────────────────────────────────────────────────

cmd_list() {
    echo -e "${BOLD}  Règles de port forwarding (${CONF_DIR})${NC}"
    echo ""

    if [[ ! -d "$CONF_DIR" ]]; then
        log_warn "$CONF_DIR n'existe pas. Lancez : $0 setup"
        return
    fi

    local count=0 f line
    printf "  ${BOLD}%-6s  %-12s  %-22s  %s${NC}\n" "PROTO" "PORT HÔTE" "DESTINATION" "FICHIER"
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        while IFS= read -r line; do
            if [[ "$line" =~ $RULE_REGEX ]]; then
                count=$(( count + 1 ))
                printf "  ${CYAN}%-6s${NC}  ${GREEN}%-12s${NC}  ${YELLOW}%-22s${NC}  %s\n" \
                    "${BASH_REMATCH[1]}" ":${BASH_REMATCH[2]}" \
                    "${BASH_REMATCH[3]}:${BASH_REMATCH[4]}" "${f##*/}"
            fi
        done < "$f"
    done < <(rule_files)

    echo ""
    echo -e "  ${BOLD}Total : $count règle(s)${NC} — plage auto : ${PORT_RANGE_START}-${PORT_RANGE_END}"
}

# ── Commandes : check / apply ────────────────────────────────────────────────

cmd_check() {
    check_root
    if [[ ! -f "$MAIN_CONF" ]]; then
        log_error "$MAIN_CONF introuvable. Lancez d'abord : $0 setup"
        exit 1
    fi
    if ! nft -c -f "$MAIN_CONF"; then
        log_error "Erreur de syntaxe : configuration NON appliquée."
        exit 1
    fi
    log_success "Syntaxe valide."
}

cmd_apply() {
    cmd_check
    log_info "Application de la configuration (table ip ${NFT_TABLE} uniquement)..."
    nft -f "$MAIN_CONF"
    if [[ -f "$SYSTEMD_UNIT" ]]; then
        systemctl enable --quiet nft-portfw.service
        # Démarre le service s'il ne l'est pas (nft -f est idempotent)
        systemctl start nft-portfw.service
    fi
    log_success "Configuration appliquée et persistante au redémarrage."
    nft list chain ip "$NFT_TABLE" portfw | grep dnat | sed 's/^\s*/  /' || true
}

# ── Commande : status ────────────────────────────────────────────────────────

cmd_status() {
    command -v nft &>/dev/null || { log_error "nft n'est pas installé !"; return 1; }
    log_info "$(nft --version)"
    log_info "WAN=${WAN_IF}  réseaux internes=${LAN_NETS}"
    log_info "ip_forward=$(cat /proc/sys/net/ipv4/ip_forward)"
    if [[ -f "$MAIN_CONF" ]]; then
        log_success "$MAIN_CONF présent"
    else
        log_warn "$MAIN_CONF absent (lancez setup)"
    fi
    log_info "Règles configurées : $(rule_files | wc -l)"
    if [[ $EUID -eq 0 ]]; then
        if nft list table ip "$NFT_TABLE" &>/dev/null; then
            log_success "Table ip ${NFT_TABLE} chargée"
        else
            log_warn "Table ip ${NFT_TABLE} non chargée (lancez apply)"
        fi
        log_info "Service : $(systemctl is-enabled nft-portfw.service 2>/dev/null || echo absent)"
    fi
}

# ── Aide ─────────────────────────────────────────────────────────────────────

cmd_help() {
    echo -e "$(cat <<EOF
${BOLD}nft-portfw.sh${NC} — NAT et port forwarding nftables (table dédiée « ip ${NFT_TABLE} »)

${BOLD}USAGE :${NC} $0 [-y] <commande> [arguments]

${BOLD}COMMANDES :${NC}
    ${GREEN}setup${NC}                                Génère ${MAIN_CONF} et le service systemd
    ${GREEN}add${NC} <proto> <ip> <port> [host_port]  Ajoute une règle de port forwarding
    ${GREEN}remove${NC} <proto> <ip> <port>           Supprime une règle
    ${GREEN}list${NC}                                 Liste les règles configurées
    ${GREEN}check${NC}                                Vérifie la syntaxe sans rien appliquer
    ${GREEN}apply${NC}                                Applique la configuration
    ${GREEN}status${NC}                               Affiche l'état

${BOLD}OPTIONS :${NC}
    ${GREEN}-y, --yes${NC}                            Répond oui aux confirmations

Port hôte automatique : hash de IP+port dans ${CYAN}${PORT_RANGE_START}-${PORT_RANGE_END}${NC},
en évitant les ports déjà alloués et ceux écoutés par le host.

${BOLD}EXEMPLES :${NC}
    PORTFW_LAN_NETS=10.10.10.0/24 $0 setup
    $0 add tcp 10.10.10.110 80             # port auto
    $0 add tcp 10.10.10.110 443 20443      # port manuel
    $0 -y remove tcp 10.10.10.110 80
    $0 apply
EOF
)"
}

# ── Point d'entrée ───────────────────────────────────────────────────────────

main() {
    while [[ "${1:-}" == -* ]]; do
        case "$1" in
            -y|--yes) ASSUME_YES=1; shift ;;
            -h|--help) cmd_help; exit 0 ;;
            *) log_error "Option inconnue : $1"; exit 1 ;;
        esac
    done

    local cmd="${1:-help}"
    shift || true

    case "$cmd" in
        setup)   cmd_setup "$@" ;;
        add)     cmd_add "$@" ;;
        remove)  cmd_remove "$@" ;;
        list)    cmd_list "$@" ;;
        check)   cmd_check "$@" ;;
        apply)   cmd_apply "$@" ;;
        status)  cmd_status "$@" ;;
        help)    cmd_help ;;
        *)
            log_error "Commande inconnue : $cmd"
            cmd_help
            exit 1
            ;;
    esac
}

main "$@"
