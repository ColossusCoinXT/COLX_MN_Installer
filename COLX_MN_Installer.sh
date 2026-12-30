#!/usr/bin/env bash
#
# ColossusXT (COLX) masternode installer
#
# Installs the official prebuilt COLX daemon and sets up a masternode as a
# hardened systemd service running under a dedicated, unprivileged user.
#
# Supported: any systemd-based Linux with apt, dnf/yum, pacman or zypper
# (Ubuntu, Debian, Raspberry Pi OS, RHEL/Rocky/Alma/CentOS Stream, Fedora,
# Arch/Manjaro, openSUSE/SLES) on x86_64, i686 or 32-bit ARM (armv6/armv7).
#
# Usage: see --help
#
set -Eeuo pipefail

REPO_SLUG="ColossusCoinXT/ColossusCoinXT"
FALLBACK_VERSION="1.2.5"

COIN_NAME="ColossusXT"
CONFIG_FILE="ColossusXT.conf"
COIN_PORT=51572
COIN_RPC_PORT=$((COIN_PORT + 1))
COIN_DAEMON="/usr/local/bin/colxd"
COIN_CLI="/usr/local/bin/colx-cli"
COIN_TX="/usr/local/bin/colx-tx"
SERVICE_NAME="${COIN_NAME}"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

# Options (all can be preset through the environment for unattended installs)
VERSION="${COLX_VERSION:-}"
SERVICE_USER="${COLX_USER:-colx}"
NODEIP="${COLX_IP:-}"
COINKEY="${COLX_KEY:-}"
ASSUME_YES="${COLX_YES:-0}"
SKIP_FIREWALL="${COLX_SKIP_FIREWALL:-0}"
MODE="install"

if [[ -t 1 ]]; then
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'; NC=$'\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; NC=''
fi

TMP_DIR=""
PKG_MGR=""
ARCH_TRIPLET=""
DATADIR=""

log()  { printf '%s\n' "$*"; }
ok()   { printf '%s%s%s\n' "$GREEN" "$*" "$NC"; }
warn() { printf '%sWARNING:%s %s\n' "$YELLOW" "$NC" "$*" >&2; }
die()  { printf '%sERROR:%s %s\n' "$RED" "$NC" "$*" >&2; exit 1; }

cleanup() { [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && rm -rf "$TMP_DIR"; return 0; }
trap cleanup EXIT
trap 'die "Unexpected failure on line $LINENO."' ERR

usage() {
    cat <<EOF
${COIN_NAME} masternode installer

Usage: $0 [options]

  --upgrade              Replace the installed binaries with the target version
                         and restart the service (keeps config and keys)
  --version X.Y.Z        Install this release instead of the latest one
  --user NAME            Service user (default: colx)
  --ip ADDRESS           Public IPv4 address of this server (default: detected)
  --key PRIVKEY          Masternode private key (default: generated, or prompted)
  --skip-firewall        Do not touch the firewall
  -y, --yes              Do not prompt; accept defaults
  -h, --help             Show this help

Environment equivalents: COLX_VERSION COLX_USER COLX_IP COLX_KEY COLX_YES
COLX_SKIP_FIREWALL.
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --upgrade)       MODE="upgrade" ;;
            --version)       VERSION="${2:?--version needs a value}"; shift ;;
            --user)          SERVICE_USER="${2:?--user needs a value}"; shift ;;
            --ip)            NODEIP="${2:?--ip needs a value}"; shift ;;
            --key)           COINKEY="${2:?--key needs a value}"; shift ;;
            --skip-firewall) SKIP_FIREWALL=1 ;;
            -y|--yes)        ASSUME_YES=1 ;;
            -h|--help)       usage; exit 0 ;;
            *)               usage >&2; die "Unknown option: $1" ;;
        esac
        shift
    done
    VERSION="${VERSION#v}"
    [[ -z "$VERSION" || "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || die "Invalid version: $VERSION"
    [[ "$SERVICE_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "Invalid user name: $SERVICE_USER"
}

# Read a line from the terminal even when the script itself is piped into bash.
prompt() {
    local __var="$1" __text="$2" __reply=""
    if [[ "$ASSUME_YES" == 1 ]]; then
        printf -v "$__var" '%s' ""
        return 0
    fi
    if [[ -r /dev/tty ]]; then
        read -r -p "$__text" __reply </dev/tty || true
    fi
    printf -v "$__var" '%s' "$__reply"
}

# ---------------------------------------------------------------------------
# System detection
# ---------------------------------------------------------------------------

detect_system() {
    [[ "$(uname -s)" == "Linux" ]] || die "Linux is required."
    [[ $EUID -eq 0 ]] || die "Run as root (for example: sudo bash $0)."

    local pretty="Linux"
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        pretty="$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-${NAME:-Linux}}")"
    fi

    if   command -v apt-get >/dev/null 2>&1; then PKG_MGR="apt"
    elif command -v dnf     >/dev/null 2>&1; then PKG_MGR="dnf"
    elif command -v yum     >/dev/null 2>&1; then PKG_MGR="yum"
    elif command -v pacman  >/dev/null 2>&1; then PKG_MGR="pacman"
    elif command -v zypper  >/dev/null 2>&1; then PKG_MGR="zypper"
    else die "No supported package manager found (apt, dnf, yum, pacman, zypper)."
    fi

    [[ -d /run/systemd/system ]] || die "systemd is required but is not running on this system (${pretty})."

    case "$(uname -m)" in
        x86_64|amd64)   ARCH_TRIPLET="x86_64-linux-gnu" ;;
        i386|i486|i586|i686) ARCH_TRIPLET="i686-pc-linux-gnu" ;;
        armv7l|armv6l|armhf) ARCH_TRIPLET="arm-linux-gnueabihf" ;;
        aarch64|arm64)
            die "No native 64-bit ARM build is published. A 32-bit ARM build exists but needs armhf userland support; install on an x86_64 server or build from source." ;;
        *) die "Unsupported CPU architecture: $(uname -m)" ;;
    esac

    log "System: ${pretty} ($(uname -m)), package manager: ${PKG_MGR}"
}

# ---------------------------------------------------------------------------
# Packages
# ---------------------------------------------------------------------------

pkg_install() {
    case "$PKG_MGR" in
        apt)
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq
            apt-get install -y -qq --no-install-recommends "$@" ;;
        dnf)    dnf install -y -q "$@" ;;
        yum)    yum install -y -q "$@" ;;
        pacman) pacman -Sy --noconfirm --needed "$@" ;;
        zypper) zypper --non-interactive --quiet install "$@" ;;
    esac
}

install_dependencies() {
    # Only install what is missing; this avoids conflicts such as curl vs
    # curl-minimal on RHEL-family images.
    local pkgs=() ip_pkg="iproute2"
    [[ "$PKG_MGR" == dnf || "$PKG_MGR" == yum ]] && ip_pkg="iproute"
    command -v curl      >/dev/null 2>&1 || pkgs+=(curl ca-certificates)
    command -v tar       >/dev/null 2>&1 || pkgs+=(tar)
    command -v gzip      >/dev/null 2>&1 || pkgs+=(gzip)
    command -v ss        >/dev/null 2>&1 || pkgs+=("$ip_pkg")
    command -v sha256sum >/dev/null 2>&1 || pkgs+=(coreutils)
    if [[ ${#pkgs[@]} -gt 0 ]]; then
        log "Installing required packages: ${pkgs[*]}"
        pkg_install "${pkgs[@]}" >/dev/null
    fi
}

# ---------------------------------------------------------------------------
# Download
# ---------------------------------------------------------------------------

resolve_version() {
    [[ -n "$VERSION" ]] && return 0
    local tag
    tag="$(curl -fsSL --retry 3 --connect-timeout 10 \
        "https://api.github.com/repos/${REPO_SLUG}/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([0-9][0-9.]*\)".*/\1/p' | head -n1 || true)"
    if [[ -n "$tag" ]]; then
        VERSION="$tag"
    else
        warn "Could not query the latest release; falling back to ${FALLBACK_VERSION}."
        VERSION="$FALLBACK_VERSION"
    fi
}

download_node() {
    local file="colx-${VERSION}-${ARCH_TRIPLET}.tar.gz"
    local base="https://github.com/${REPO_SLUG}/releases/download/v${VERSION}"

    TMP_DIR="$(mktemp -d)"
    log "Downloading ${COIN_NAME} ${VERSION} (${ARCH_TRIPLET})..."
    curl -fsSL --retry 3 --connect-timeout 15 -o "${TMP_DIR}/${file}" "${base}/${file}" \
        || die "Download failed: ${base}/${file}"

    local actual expected=""
    actual="$(sha256sum "${TMP_DIR}/${file}" | awk '{print $1}')"
    if curl -fsSL --retry 2 --connect-timeout 15 -o "${TMP_DIR}/SHA256SUMS" "${base}/SHA256SUMS.asc" 2>/dev/null \
        || curl -fsSL --retry 2 --connect-timeout 15 -o "${TMP_DIR}/SHA256SUMS" "${base}/SHA256SUMS" 2>/dev/null; then
        expected="$(grep -F "$file" "${TMP_DIR}/SHA256SUMS" | awk '{print $1}' | head -n1 || true)"
    fi
    if [[ -n "$expected" ]]; then
        [[ "$expected" == "$actual" ]] || die "Checksum mismatch for ${file} (expected ${expected}, got ${actual})."
        ok "SHA256 verified: ${actual}"
    else
        warn "No published checksum found for this release. SHA256 of the download: ${actual}"
    fi

    tar -xzf "${TMP_DIR}/${file}" -C "$TMP_DIR" || die "Unpacking the archive failed."
    local bin
    for bin in colxd colx-cli colx-tx; do
        local found
        found="$(find "$TMP_DIR" -type f -name "$bin" | head -n1)"
        [[ -n "$found" ]] || die "'${bin}' not found in the archive."
        install -m 0755 "$found" "/usr/local/bin/${bin}"
    done
    ok "Installed binaries to /usr/local/bin"
}

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------

detect_public_ip() {
    local url ip
    for url in https://icanhazip.com https://api.ipify.org https://ifconfig.me/ip; do
        ip="$(curl -s4 --connect-timeout 5 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            printf '%s' "$ip"
            return 0
        fi
    done
    return 1
}

resolve_ip() {
    if [[ -z "$NODEIP" ]]; then
        NODEIP="$(detect_public_ip || true)"
    fi
    if [[ -z "$NODEIP" ]]; then
        prompt NODEIP "Could not detect the public IPv4 address. Enter it: "
    fi
    [[ "$NODEIP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "A valid public IPv4 address is required (use --ip)."
    log "Public IP: ${NODEIP}"
}

ssh_port() {
    local p=""
    if command -v sshd >/dev/null 2>&1; then
        p="$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}' || true)"
    fi
    if [[ -z "$p" ]]; then
        p="$(ss -H -tlnp 2>/dev/null | awk '/sshd/ {n=split($4,a,":"); print a[n]; exit}' || true)"
    fi
    printf '%s' "${p:-22}"
}

configure_firewall() {
    [[ "$SKIP_FIREWALL" == 1 ]] && { log "Skipping firewall (requested)."; return 0; }
    local sshp; sshp="$(ssh_port)"

    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
        firewall-cmd --permanent --add-port="${COIN_PORT}/tcp" >/dev/null
        firewall-cmd --permanent --add-port="${sshp}/tcp" >/dev/null
        firewall-cmd --reload >/dev/null
        ok "firewalld: opened ${COIN_PORT}/tcp (SSH ${sshp}/tcp kept open)"
        return 0
    fi

    if ! command -v ufw >/dev/null 2>&1 && [[ "$PKG_MGR" == apt ]]; then
        pkg_install ufw >/dev/null || { warn "Could not install ufw; skipping firewall."; return 0; }
    fi
    if command -v ufw >/dev/null 2>&1; then
        ufw allow "${sshp}/tcp" >/dev/null
        ufw limit "${sshp}/tcp" >/dev/null
        ufw allow "${COIN_PORT}/tcp" >/dev/null
        ufw default allow outgoing >/dev/null
        ufw --force enable >/dev/null
        ok "ufw: opened ${COIN_PORT}/tcp (SSH ${sshp}/tcp rate-limited and kept open)"
        return 0
    fi

    warn "No supported firewall tool found. Make sure TCP ${COIN_PORT} is reachable from the internet."
}

# ---------------------------------------------------------------------------
# Node configuration
# ---------------------------------------------------------------------------

create_user() {
    if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
        useradd --system --create-home --shell /usr/sbin/nologin "$SERVICE_USER" \
            || useradd -r -m -s /sbin/nologin "$SERVICE_USER" \
            || die "Could not create user ${SERVICE_USER}."
    fi
    local home
    home="$(getent passwd "$SERVICE_USER" | cut -d: -f6)"
    DATADIR="${home}/.${COIN_NAME}"
    mkdir -p "$DATADIR"
    chown -R "${SERVICE_USER}:" "$DATADIR"
    chmod 700 "$DATADIR"
}

rand_string() { head -c 256 /dev/urandom | tr -dc 'A-Za-z0-9' | head -c "$1"; }

create_config() {
    local conf="${DATADIR}/${CONFIG_FILE}"
    local rpcuser rpcpass
    rpcuser="$(rand_string 12)"; rpcpass="$(rand_string 32)"
    umask 077
    cat > "$conf" <<EOF
rpcuser=${rpcuser}
rpcpassword=${rpcpass}
rpcallowip=127.0.0.1
rpcport=${COIN_RPC_PORT}
listen=1
server=1
port=${COIN_PORT}
logtimestamps=1
maxconnections=256
addnode=seed.colossusxt.io
addnode=seed.colossuscoinxt.org
addnode=seed.colossusxt.org
addnode=seed.colxt.net
EOF
    chown "${SERVICE_USER}:" "$conf"
    chmod 600 "$conf"
}

write_service() {
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=${COIN_NAME} masternode daemon
After=network-online.target
Wants=network-online.target

[Service]
User=${SERVICE_USER}
Group=${SERVICE_USER}
Type=simple
ExecStart=${COIN_DAEMON} -printtoconsole -daemon=0 -conf=${DATADIR}/${CONFIG_FILE} -datadir=${DATADIR}
ExecStop=-${COIN_CLI} -conf=${DATADIR}/${CONFIG_FILE} -datadir=${DATADIR} stop
Restart=on-failure
RestartSec=15
TimeoutStartSec=120
TimeoutStopSec=120
StartLimitIntervalSec=300
StartLimitBurst=5

# Hardening
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=full
ProtectHome=read-only
ReadWritePaths=${DATADIR}
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
}

cli() { "$COIN_CLI" -conf="${DATADIR}/${CONFIG_FILE}" -datadir="${DATADIR}" "$@"; }

generate_key() {
    log "Starting the daemon to generate a masternode private key..."
    systemctl start "$SERVICE_NAME"
    local i key=""
    for i in $(seq 1 60); do
        if key="$(cli masternode genkey 2>/dev/null)" && [[ -n "$key" ]]; then
            COINKEY="$key"
            return 0
        fi
        sleep 5
    done
    die "Could not generate a key within 5 minutes. Check: journalctl -u ${SERVICE_NAME}"
}

obtain_key() {
    if [[ -z "$COINKEY" ]]; then
        prompt COINKEY "Enter your ${COIN_NAME} masternode private key (leave blank to generate one): "
    fi
    if [[ -z "$COINKEY" ]]; then
        generate_key
        systemctl stop "$SERVICE_NAME"
    fi
    [[ "$COINKEY" =~ ^[A-Za-z0-9]{40,64}$ ]] || die "That does not look like a valid masternode private key."
}

finish_config() {
    cat >> "${DATADIR}/${CONFIG_FILE}" <<EOF
masternode=1
externalip=${NODEIP}:${COIN_PORT}
masternodeprivkey=${COINKEY}
EOF
}

# ---------------------------------------------------------------------------
# Flows
# ---------------------------------------------------------------------------

check_not_installed() {
    if [[ -f "$SERVICE_FILE" ]] || pgrep -x colxd >/dev/null 2>&1; then
        die "${COIN_NAME} appears to be installed already. Use --upgrade to update it."
    fi
}

summary() {
    cat <<EOF

================================================================================
${COIN_NAME} masternode is installed and starting (port ${COIN_PORT}).

  Service user : ${SERVICE_USER}
  Config       : ${DATADIR}/${CONFIG_FILE}
  Binaries     : /usr/local/bin/{colxd,colx-cli,colx-tx}

  Status  : systemctl status ${SERVICE_NAME}
  Logs    : journalctl -u ${SERVICE_NAME} -f
  Start   : systemctl start ${SERVICE_NAME}
  Stop    : systemctl stop ${SERVICE_NAME}

  CLI     : sudo -u ${SERVICE_USER} colx-cli -datadir=${DATADIR} masternode status

  Wallet masternode.conf entry:
    <alias> ${NODEIP}:${COIN_PORT} ${COINKEY} <collateral txid> <output index>

Keep the private key secret. Back up ${DATADIR}/${CONFIG_FILE}.
================================================================================
EOF
}

do_install() {
    check_not_installed
    install_dependencies
    resolve_version
    download_node
    resolve_ip
    create_user
    create_config
    write_service
    obtain_key
    finish_config
    configure_firewall
    systemctl enable --now "$SERVICE_NAME" >/dev/null 2>&1
    sleep 5
    systemctl is-active --quiet "$SERVICE_NAME" \
        || die "${COIN_NAME} is not running. Check: journalctl -u ${SERVICE_NAME} -n 50"
    summary
}

do_upgrade() {
    [[ -f "$SERVICE_FILE" ]] || die "No existing ${COIN_NAME} service found; run without --upgrade to install."
    install_dependencies
    resolve_version
    download_node
    systemctl restart "$SERVICE_NAME"
    sleep 5
    systemctl is-active --quiet "$SERVICE_NAME" \
        || die "${COIN_NAME} did not come back after the upgrade. Check: journalctl -u ${SERVICE_NAME} -n 50"
    ok "Upgraded to ${COIN_NAME} ${VERSION}."
}

main() {
    parse_args "$@"
    detect_system
    case "$MODE" in
        install) do_install ;;
        upgrade) do_upgrade ;;
    esac
}

main "$@"
