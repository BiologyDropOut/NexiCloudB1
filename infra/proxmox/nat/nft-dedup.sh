#!/usr/bin/env bash
#===============================================================================
#  nft-dedup.sh — Détecteur et nettoyeur de doublons de port forwarding
#
#  Ce script analyse les fichiers .nft dans /etc/nftables.conf.d/ et :
#    1. Détecte les doublons de port hôte (même port, même protocole)
#    2. Détecte les doublons de destination (même IP:port, même protocole)
#    3. Propose de supprimer les fichiers en doublon (garde le premier trouvé)
#
#  Version corrigée pour le PoC NexiCloud (source : BiologyDropOut/PMX_Scripts) :
#  reconnaît le format de nft-portfw.sh (table « ip portfw ») et l'ancien
#  format (« ip nat prerouting »), et fonctionne sans terminal.
#
#  Usage :
#    nft-dedup.sh                — Analyse et affiche les doublons
#    nft-dedup.sh --fix          — Analyse et supprime les doublons (interactif)
#    nft-dedup.sh --fix --yes    — Supprime les doublons sans confirmation
#    nft-dedup.sh --dry-run      — Synonyme du mode par défaut (lecture seule)
#===============================================================================

set -euo pipefail

# ── Configuration ─────────────────────────────────────────────────────────────
CONF_DIR="${PORTFW_CONF_DIR:-/etc/nftables.conf.d}"

# Nouveau format (nft-portfw.sh corrigé) et ancien format (ip nat prerouting)
RULE_REGEX='^add rule ip (portfw portfw|nat prerouting) (tcp|udp) dport ([0-9]+) dnat to ([0-9.]+):([0-9]+)$'

# Couleurs
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BOLD='\033[1m'
NC='\033[0m'

# Mode
FIX_MODE=0
AUTO_YES=0

# ── Fonctions utilitaires ─────────────────────────────────────────────────────

log_info()    { echo -e "${GREEN}[INFO]${NC} $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error()   { echo -e "${RED}[ERREUR]${NC} $*" >&2; }
log_success() { echo -e "${GREEN}[OK]${NC} $*"; }

check_root() {
    if [[ $EUID -ne 0 && $FIX_MODE -eq 1 ]]; then
        log_error "Le mode --fix nécessite les droits root (sudo)."
        exit 1
    fi
}

# ── Structures de données ────────────────────────────────────────────────────
# On utilise des tableaux associatifs pour tracker les ports et destinations

declare -A PORT_MAP        # clé: "proto:host_port" → valeur: "fichier"
declare -A DEST_MAP        # clé: "proto:dest_ip:dest_port" → valeur: "fichier"
declare -a DUP_PORT_FILES  # fichiers avec doublons de port hôte
declare -a DUP_DEST_FILES  # fichiers avec doublons de destination
declare -a DUP_MESSAGES    # messages descriptifs des doublons

DUP_PORT_FILES=()
DUP_DEST_FILES=()
DUP_MESSAGES=()

# ── Analyse ──────────────────────────────────────────────────────────────────

analyze_rules() {
    if [[ ! -d "$CONF_DIR" ]]; then
        log_error "$CONF_DIR n'existe pas."
        exit 1
    fi

    local files=()
    mapfile -t files < <(find "$CONF_DIR" -maxdepth 1 -type f -name '*.nft' | sort)
    local file_count=${#files[@]}

    if (( file_count == 0 )); then
        log_info "Aucun fichier .nft trouvé dans $CONF_DIR"
        exit 0
    fi

    log_info "Analyse de $file_count fichier(s) .nft dans $CONF_DIR..."
    echo ""

    local total_rules=0
    local dup_port_count=0
    local dup_dest_count=0

    for f in "${files[@]}"; do
        local basename_f="${f##*/}"

        # shellcheck disable=SC2094 # $f est seulement lu et comparé, jamais écrit
        while IFS= read -r line; do
            if [[ "$line" =~ $RULE_REGEX ]]; then
                local proto="${BASH_REMATCH[2]}"
                local host_port="${BASH_REMATCH[3]}"
                local dest_ip="${BASH_REMATCH[4]}"
                local dest_port="${BASH_REMATCH[5]}"

                total_rules=$((total_rules + 1))

                local port_key="${proto}:${host_port}"
                local dest_key="${proto}:${dest_ip}:${dest_port}"

                # ── Vérifier doublon de port hôte ──
                if [[ -n "${PORT_MAP[$port_key]:-}" ]]; then
                    local existing="${PORT_MAP[$port_key]}"
                    dup_port_count=$((dup_port_count + 1))
                    DUP_PORT_FILES+=("$f")
                    DUP_MESSAGES+=("PORT HÔTE en doublon : ${proto} :${host_port} — dans '${basename_f}' (déjà dans '${existing##*/}')")
                else
                    PORT_MAP["$port_key"]="$f"
                fi

                # ── Vérifier doublon de destination ──
                if [[ -n "${DEST_MAP[$dest_key]:-}" ]]; then
                    local existing="${DEST_MAP[$dest_key]}"
                    # Ne compter comme doublon destination que si c'est un fichier différent
                    if [[ "$existing" != "$f" ]]; then
                        dup_dest_count=$((dup_dest_count + 1))
                        DUP_DEST_FILES+=("$f")
                        DUP_MESSAGES+=("DESTINATION en doublon : ${proto} ${dest_ip}:${dest_port} — dans '${basename_f}' (déjà dans '${existing##*/}')")
                    fi
                else
                    DEST_MAP["$dest_key"]="$f"
                fi
            fi
        done < "$f"
    done

    # ── Rapport ──────────────────────────────────────────────────────────────

    echo -e "${BOLD}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  Rapport de doublons — nftables port forwarding${NC}"
    echo -e "${BOLD}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  Fichiers analysés  : ${BOLD}$file_count${NC}"
    echo -e "  Règles trouvées    : ${BOLD}$total_rules${NC}"

    if (( dup_port_count == 0 && dup_dest_count == 0 )); then
        echo ""
        log_success "Aucun doublon détecté ! Tout est propre."
        echo ""
        return 0
    fi

    echo -e "  Doublons port hôte : ${RED}${BOLD}$dup_port_count${NC}"
    echo -e "  Doublons dest.     : ${YELLOW}${BOLD}$dup_dest_count${NC}"
    echo ""

    echo -e "${BOLD}  Détail des doublons :${NC}"
    echo -e "  ─────────────────────────────────────────────────────────────"

    for msg in "${DUP_MESSAGES[@]}"; do
        if [[ "$msg" == PORT* ]]; then
            echo -e "  ${RED}✗${NC} $msg"
        else
            echo -e "  ${YELLOW}⚠${NC} $msg"
        fi
    done

    echo ""

    return 1
}

# ── Nettoyage des doublons ───────────────────────────────────────────────────

cleanup_duplicates() {
    # Collecter les fichiers uniques à supprimer
    declare -A files_to_remove

    for f in "${DUP_PORT_FILES[@]}"; do
        files_to_remove["$f"]=1
    done
    for f in "${DUP_DEST_FILES[@]}"; do
        files_to_remove["$f"]=1
    done

    local remove_count=${#files_to_remove[@]}

    if (( remove_count == 0 )); then
        log_info "Rien à supprimer."
        return
    fi

    echo -e "${BOLD}  Fichiers à supprimer ($remove_count) :${NC}"
    echo ""

    for f in "${!files_to_remove[@]}"; do
        echo -e "    ${RED}✗${NC} ${f##*/}"
        # Afficher le contenu de la règle
        grep "^add rule" "$f" 2>/dev/null | sed 's/^/      /' || true
    done

    echo ""

    if (( AUTO_YES == 0 )); then
        if [[ ! -t 0 ]]; then
            log_error "Confirmation requise mais pas de terminal : relancez avec --yes."
            exit 1
        fi
        echo -n -e "  ${BOLD}Supprimer ces $remove_count fichier(s) ? [o/N] :${NC} "
        read -r answer
        if [[ "${answer,,}" != "o" && "${answer,,}" != "oui" ]]; then
            log_info "Annulé. Aucun fichier supprimé."
            return
        fi
    fi

    echo ""
    for f in "${!files_to_remove[@]}"; do
        rm -f "$f"
        log_success "Supprimé : ${f##*/}"
    done

    echo ""
    log_success "$remove_count fichier(s) en doublon supprimé(s)."
    log_info "N'oubliez pas d'appliquer : nft-portfw.sh apply"
}

# Le port est-il écouté par un service du host ? (colonne « Local Address:Port »)
is_port_listening() {
    local port="$1" proto="$2" flag="-tlnH"
    [[ "$proto" == "udp" ]] && flag="-ulnH"
    ss "$flag" 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${port}\$"
}

# ── Vérification supplémentaire : ports système en conflit ───────────────────

check_system_conflicts() {
    echo ""
    echo -e "${BOLD}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}  Vérification des conflits avec les ports système${NC}"
    echo -e "${BOLD}═══════════════════════════════════════════════════════════════${NC}"
    echo ""

    local conflicts=0

    for port_key in "${!PORT_MAP[@]}"; do
        local proto="${port_key%%:*}"
        local host_port="${port_key##*:}"
        local file="${PORT_MAP[$port_key]}"

        if is_port_listening "$host_port" "$proto"; then
            echo -e "  ${RED}✗${NC} Port ${proto} :${host_port} est déjà utilisé par un service système"
            echo "      Fichier : ${file##*/}"
            conflicts=$((conflicts + 1))
        fi
    done

    if (( conflicts == 0 )); then
        log_success "Aucun conflit avec les ports système détecté."
    else
        echo ""
        log_warn "$conflicts conflit(s) détecté(s) avec des ports système !"
        log_info "Ces ports hôte sont déjà utilisés par d'autres services."
    fi

    echo ""
}

# ── Aide ─────────────────────────────────────────────────────────────────────

cmd_help() {
    cat <<EOF
${BOLD}nft-dedup.sh${NC} — Détecteur et nettoyeur de doublons nftables

${BOLD}USAGE :${NC}
    $0 [options]

${BOLD}OPTIONS :${NC}
    ${GREEN}(aucune)${NC}             Analyse seule, affiche les doublons (lecture seule)
    ${GREEN}--dry-run${NC}            Synonyme du mode par défaut
    ${GREEN}--fix${NC}                Analyse et propose de supprimer les doublons
    ${GREEN}--fix --yes${NC}          Supprime les doublons sans confirmation
    ${GREEN}--check-system${NC}       Vérifie aussi les conflits avec les ports système
    ${GREEN}-h, --help${NC}           Affiche cette aide

${BOLD}TYPES DE DOUBLONS DÉTECTÉS :${NC}
    ${RED}PORT HÔTE${NC}   Deux règles utilisent le même port d'entrée (proto+port)
                → Conflit ! Une seule règle peut écouter sur un port donné

    ${YELLOW}DESTINATION${NC} Deux règles pointent vers la même destination (proto+ip:port)
                → Redondant, le trafic arrive déjà via la première règle

${BOLD}EXEMPLES :${NC}
    $0                           # Voir les doublons
    $0 --check-system            # + vérifier les conflits système
    sudo $0 --fix                # Supprimer interactivement
    sudo $0 --fix --yes          # Supprimer automatiquement

EOF
}

# ── Point d'entrée ───────────────────────────────────────────────────────────

main() {
    local check_system=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --fix)
                FIX_MODE=1
                ;;
            --yes|-y)
                AUTO_YES=1
                ;;
            --dry-run)
                FIX_MODE=0
                ;;
            --check-system)
                check_system=1
                ;;
            -h|--help|help)
                cmd_help
                exit 0
                ;;
            *)
                log_error "Option inconnue : $1"
                cmd_help
                exit 1
                ;;
        esac
        shift
    done

    check_root

    # Analyse
    local has_duplicates=0
    analyze_rules || has_duplicates=1

    # Vérification des conflits système
    if (( check_system )); then
        check_system_conflicts
    fi

    # Nettoyage si demandé
    if (( FIX_MODE && has_duplicates )); then
        cleanup_duplicates
    elif (( FIX_MODE && !has_duplicates )); then
        log_info "Rien à nettoyer."
    fi
}

main "$@"

