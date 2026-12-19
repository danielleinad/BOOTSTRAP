#!/usr/bin/env bash
# =============================================================================
#  CYBERBOX — Bootstrap de entorno de ciberseguridad (CLI + sway opcional)
# -----------------------------------------------------------------------------
#  Funciona en: máquina física, VM y contenedor (Docker/Podman/LXC).
#  Familias   : Debian (ubuntu, debian, kali, parrot, mint, lmde, derivadas)
#               Arch   (arch, blackarch, manjaro y derivadas)
#               Fedora (fedora, rhel-like, best effort)
#  Requiere   : bash, root o sudo. (curl se instala solo si falta)
# =============================================================================

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# ------------------------------------------------------------------ funciones
info()  { printf '\033[1;34m[+] %s\033[0m\n' "$*"; }
ok()    { printf '\033[1;32m[✓] %s\033[0m\n' "$*"; }
warn()  { printf '\033[1;33m[!] %s\033[0m\n' "$*"; }
fail()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
CYBERBOX — bootstrap de entorno de ciberseguridad

Uso: ./bootstrap.sh [opciones]

  --distro <nombre>   ubuntu, debian, kali, parrot, mint, lmde, arch, blackarch, fedora
  --lite              Herramientas esenciales y ligeras
  --complete          Catálogo completo
  --gui               Entorno gráfico tiling (sway + waybar + terminal + wofi + mako)
  --no-gui            Solo CLI (zsh + tmux + neovim + herramientas)
  --no-upgrade        No actualizar todo el sistema (solo refrescar índices; útil en Docker)
  --kb <layout>       Distribución de teclado para sway (default: latam)
  --force             Continuar aunque --distro no coincida con lo detectado
  -h, --help          Esta ayuda

Ejemplos:
  sudo ./bootstrap.sh --distro ubuntu --lite --gui
  sudo ./bootstrap.sh --distro parrot --complete --no-gui
  ./bootstrap.sh --lite --no-gui --no-upgrade      # dentro de Docker (root)
  sudo ./bootstrap.sh                              # pregunta lo que falte
EOF
  exit 0
}

# ---------------------------------------------------- variables globales
DISTRO_ARG=""; PROFILE=""; GUI_MODE=""; FORCE=0; NO_UPGRADE=0
KB_LAYOUT="${KB_LAYOUT:-latam}"
IS_CONTAINER=0; IS_VM=0
SUDO=""; OWN=""; GRP=""; HOME_DIR=""; TERM_BIN="foot"

# ---------------------------------------------------- parser de argumentos
parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --distro) DISTRO_ARG="${2:-}"; [[ -n "$DISTRO_ARG" ]] || { echo "--distro requiere un valor" >&2; exit 2; }; shift 2 ;;
      --kb)     KB_LAYOUT="${2:-}";  [[ -n "$KB_LAYOUT" ]]  || { echo "--kb requiere un valor" >&2; exit 2; }; shift 2 ;;
      --lite)       PROFILE="lite";     shift ;;
      --complete)   PROFILE="complete"; shift ;;
      --gui)        GUI_MODE="gui";     shift ;;
      --no-gui)     GUI_MODE="cli";     shift ;;
      --no-upgrade) NO_UPGRADE=1;       shift ;;
      --force)      FORCE=1;            shift ;;
      -h|--help)    usage ;;
      *) echo "Opción desconocida: $1 (usa --help)" >&2; exit 2 ;;
    esac
  done
}

# ---------------------------------------------------- entorno (VM / contenedor)
detect_env() {
  if [[ -f /.dockerenv || -f /run/.containerenv ]] \
     || grep -qaE '(docker|lxc|kubepods|containerd)' /proc/1/cgroup 2>/dev/null; then
    IS_CONTAINER=1
    info "Entorno: contenedor"
  elif command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt -q --vm 2>/dev/null; then
    IS_VM=1
    info "Entorno: máquina virtual ($(systemd-detect-virt 2>/dev/null || echo vm))"
  else
    info "Entorno: máquina directa (o virtualización no detectable)"
  fi
}

can_ask() { { : </dev/tty; } 2>/dev/null; }

# ---------------------------------------------------- detección de distro
detect_distro() {
  info "Detectando distribución..."
  [[ -r /etc/os-release ]] || fail "No existe /etc/os-release: distro no soportada"
  # shellcheck disable=SC1091
  . /etc/os-release
  DETECTED_ID="${ID:-unknown}"
  DETECTED_LIKE="${ID_LIKE:-}"
  DETECTED_NAME="${PRETTY_NAME:-$DETECTED_ID}"
  DETECTED_VER="${VERSION_ID:-rolling}"

  case "$DETECTED_ID" in
    parrot|kali|linuxmint|ubuntu|debian|lmde|pop|elementary|zorin) DETECTED_FAMILY="debian" ;;
    arch|blackarch|manjaro|endeavouros|garuda)                     DETECTED_FAMILY="arch" ;;
    fedora|rhel|rocky|almalinux|centos)                            DETECTED_FAMILY="fedora" ;;
    *)
      case "$DETECTED_LIKE" in
        *debian*|*ubuntu*)  DETECTED_FAMILY="debian" ;;
        *arch*)             DETECTED_FAMILY="arch" ;;
        *fedora*|*rhel*)    DETECTED_FAMILY="fedora" ;;
        *)                  DETECTED_FAMILY="unknown" ;;
      esac ;;
  esac
}

normalize_distro() {
  case "$1" in
    ubuntu|kubuntu|xubuntu|lubuntu) T_ID="ubuntu";    T_FAM="debian" ;;
    debian)                         T_ID="debian";    T_FAM="debian" ;;
    kali|kali-linux)                T_ID="kali";      T_FAM="debian" ;;
    parrot|parrotos|parrot-os)      T_ID="parrot";    T_FAM="debian" ;;
    mint|linuxmint)                 T_ID="linuxmint"; T_FAM="debian" ;;
    lmde)                           T_ID="lmde";      T_FAM="debian" ;;
    arch|archlinux)                 T_ID="arch";      T_FAM="arch" ;;
    blackarch)                      T_ID="blackarch"; T_FAM="arch" ;;
    fedora)                         T_ID="fedora";    T_FAM="fedora" ;;
    *)                              T_ID="";          T_FAM="" ;;
  esac
}

resolve_distro() {
  local T_ID="" T_FAM=""
  normalize_distro "${DISTRO_ARG:-$DETECTED_ID}"

  if [[ -n "$DISTRO_ARG" && -z "$T_ID" ]]; then
    fail "--distro '$DISTRO_ARG' no soportada (ubuntu debian kali parrot mint lmde arch blackarch fedora)"
  fi

  if [[ -n "$DISTRO_ARG" ]]; then
    local same=0
    [[ "$T_ID" == "$DETECTED_ID" ]] && same=1
    [[ "$T_ID" == "lmde" && "$DETECTED_ID" == "linuxmint" ]] && same=1
    if [[ "$same" -eq 0 ]]; then
      warn "El --distro '$DISTRO_ARG' NO coincide con lo detectado en /etc/os-release."
      warn "  Detectado real: $DETECTED_NAME ($DETECTED_ID) v$DETECTED_VER"
      if [[ "$FORCE" -eq 1 ]]; then
        warn "  Continuando con '$T_ID' por --force (el gestor de paquetes seguirá siendo el detectado)."
      else
        fail "Abortando. Usa el --distro correcto ($DETECTED_ID) o añade --force."
      fi
    fi
  fi

  if [[ -z "$T_ID" ]]; then T_ID="$DETECTED_ID"; T_FAM="$DETECTED_FAMILY"; fi

  FAMILY="$DETECTED_FAMILY"
  [[ "$FAMILY" == "unknown" ]] && FAMILY="$T_FAM"
  [[ -n "$FAMILY" && "$FAMILY" != "unknown" ]] || fail "No se pudo determinar la familia de la distro ($DETECTED_ID)"
  DISTRO_ID="$T_ID"
  ok "Distro objetivo: $DISTRO_ID (familia: $FAMILY)  [detectada: $DETECTED_ID v$DETECTED_VER]"
}

# ---------------------------------------------------- preguntas interactivas
ask_profile() {
  if ! can_ask; then
    warn "Sin terminal interactiva: usando --lite"; PROFILE="lite"; return 0
  fi
  echo; echo "Elige el perfil de herramientas:"
  echo "  1) --lite      : esenciales y ligeras"
  echo "  2) --complete  : catálogo completo"
  local ans; read -r -p "Selecciona (1/2): " ans </dev/tty || ans=""
  case "$ans" in
    1|lite) PROFILE="lite" ;;
    2|complete) PROFILE="complete" ;;
    *) warn "Opción no válida, asumiendo --lite"; PROFILE="lite" ;;
  esac
}

ask_gui() {
  if [[ "$IS_CONTAINER" -eq 1 ]] || ! can_ask; then
    warn "Contenedor o sin terminal interactiva: usando --no-gui"; GUI_MODE="cli"; return 0
  fi
  echo; echo "¿Instalar entorno gráfico tiling (sway)?"
  echo "  1) --gui    : sway + waybar + terminal + wofi + mako"
  echo "  2) --no-gui : solo CLI (zsh + tmux + neovim + herramientas)"
  local ans; read -r -p "Selecciona (1/2): " ans </dev/tty || ans=""
  case "$ans" in
    1|gui) GUI_MODE="gui" ;;
    2|cli|no-gui) GUI_MODE="cli" ;;
    *) warn "Opción no válida, asumiendo --no-gui"; GUI_MODE="cli" ;;
  esac
}

# ----------------------------------------------------------- privilegios
check_priv() {
  SUDO=""
  if [[ "$EUID" -ne 0 ]]; then
    command -v sudo >/dev/null 2>&1 || fail "Necesitas root o sudo. Ejecuta: sudo ./bootstrap.sh ..."
    SUDO="sudo"
  fi
}

# ------------------------------------------------ usuario objetivo y helpers
resolve_user() {
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then OWN="$SUDO_USER"; else OWN="$(id -un)"; fi
  GRP="$(id -gn "$OWN")"
  HOME_DIR="$(getent passwd "$OWN" | cut -d: -f6)"
  [[ -n "$HOME_DIR" ]] || HOME_DIR="$HOME"
}

# ejecuta un comando como el usuario real (para no dejar archivos de root en ~)
run_user() {
  if [[ "$EUID" -eq 0 && "$OWN" != "root" ]]; then
    runuser -u "$OWN" -- env HOME="$HOME_DIR" "$@"
  else
    "$@"
  fi
}

# write_cfg <ruta>  < contenido  (crea carpetas, respalda, dueño = usuario)
write_cfg() {
  local dest="$1"
  run_user mkdir -p "$(dirname "$dest")"
  if [[ -f "$dest" && ! -f "$dest.cyberbox.bak" ]]; then
    run_user cp "$dest" "$dest.cyberbox.bak"
  fi
  run_user tee "$dest" >/dev/null
}

# ------------------------------------------- gestor de paquetes (abstracción)
pm_install() {
  case "$FAMILY" in
    debian) $SUDO apt-get install -y "$@" ;;
    arch)   $SUDO pacman -S --needed --noconfirm "$@" ;;
    fedora) $SUDO dnf install -y "$@" ;;
  esac
}

update_pkgs() {
  case "$FAMILY" in
    debian)
      info "Actualizando índice de paquetes (apt update)..."
      $SUDO apt-get update -y
      if [[ "$NO_UPGRADE" -eq 0 ]]; then
        $SUDO apt-get upgrade -y || warn "apt upgrade terminó con advertencias (no crítico)"
      fi ;;
    arch)
      info "Actualizando el sistema (pacman -Syu)..."
      $SUDO pacman -Syu --noconfirm || warn "pacman -Syu terminó con advertencias (no crítico)" ;;
    fedora)
      info "Actualizando (dnf)..."
      if [[ "$NO_UPGRADE" -eq 0 ]]; then
        $SUDO dnf -y upgrade --refresh || warn "dnf upgrade terminó con advertencias (no crítico)"
      else
        $SUDO dnf -y makecache || true
      fi ;;
  esac
}

install_repos() {
  update_pkgs
  case "$FAMILY" in
    debian)
      info "Instalando dependencias base..."
      $SUDO apt-get install -y curl wget gnupg ca-certificates lsb-release ;;
    arch)
      info "Configurando Arch / BlackArch..."
      pm_install curl wget gnupg ca-certificates || true
      if [[ "$DISTRO_ID" == "blackarch" ]] && ! grep -q '^\[blackarch\]' /etc/pacman.conf; then
        warn "Distro blackarch sin repo configurado; añadiéndolo..."
      fi
      if ! grep -q 'blackarch' /etc/pacman.conf && [[ "$DISTRO_ID" == "arch" || "$DISTRO_ID" == "blackarch" ]]; then
        warn "Añadiendo repositorio BlackArch (requiere claves)..."
        if curl -fsSL -o /tmp/strap.sh https://blackarch.org/strap.sh; then
          $SUDO bash /tmp/strap.sh || warn "strap.sh falló (BlackArch no añadido, no crítico)"
          rm -f /tmp/strap.sh
        else
          warn "No se pudo descargar strap.sh de BlackArch"
        fi
      fi ;;
    fedora)
      pm_install curl wget gnupg2 ca-certificates ;;
    *) fail "Familia de distro no soportada: $FAMILY" ;;
  esac
}

# ------------------------- herramientas básicas garantizadas (binario -> paquete)
ensure_basics() {
  info "Verificando herramientas básicas esenciales..."
  # formato: "binario|pkg_debian|pkg_arch|pkg_fedora"
  local BINMAP=(
    "ifconfig|net-tools|net-tools|net-tools"
    "netstat|net-tools|net-tools|net-tools"
    "route|net-tools|net-tools|net-tools"
    "arp|net-tools|net-tools|net-tools"
    "dig|dnsutils|bind-tools|bind-utils"
    "nslookup|dnsutils|bind-tools|bind-utils"
    "host|dnsutils|bind-tools|bind-utils"
    "bat|bat|bat|bat"
    "traceroute|traceroute|traceroute|traceroute"
    "telnet|telnet|inetutils|telnet"
    "ss|iproute2|iproute2|iproute"
    "ip|iproute2|iproute2|iproute"
    "rlwrap|rlwrap|rlwrap|rlwrap"
    "proxychains4|proxychains4|proxychains-ng|proxychains-ng"
  )

  local missing=() entry bin pd pa pf chosen
  for entry in "${BINMAP[@]}"; do
    IFS='|' read -r bin pd pa pf <<< "$entry"
    command -v "$bin" >/dev/null 2>&1 && continue
    [[ "$bin" == "bat" ]] && command -v batcat >/dev/null 2>&1 && continue
    case "$FAMILY" in debian) chosen="$pd" ;; arch) chosen="$pa" ;; fedora) chosen="$pf" ;; *) chosen="" ;; esac
    if [[ -n "$chosen" ]] && [[ ! " ${missing[*]:-} " =~ " $chosen " ]]; then
      missing+=( "$chosen" )
      warn "  falta '$bin' -> paquete '$chosen'"
    fi
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    info "Instalando paquetes básicos faltantes: ${missing[*]}"
    install_pkgs "${missing[@]}"
  else
    ok "Todas las herramientas básicas ya están presentes."
  fi

  # Debian/Ubuntu: el binario de bat es 'batcat'
  if command -v batcat >/dev/null 2>&1 && ! command -v bat >/dev/null 2>&1; then
    info "Creando enlace 'bat' -> 'batcat'..."
    $SUDO ln -sf "$(command -v batcat)" /usr/local/bin/bat
  fi

  if ! command -v eza >/dev/null 2>&1; then
    info "Intentando instalar 'eza' (opcional)..."
    pm_install eza >/dev/null 2>&1 || warn "eza no disponible en este repo (se usará ls)"
  fi
}

# ----------------------------------------------------------- instalador tolerante
install_pkgs() {
  local pkgs=( "$@" ) failed=() p
  [[ ${#pkgs[@]} -eq 0 ]] && return 0
  if pm_install "${pkgs[@]}"; then return 0; fi
  warn "El lote falló (algún paquete no existe); reintentando uno a uno..."
  for p in "${pkgs[@]}"; do
    pm_install "$p" >/dev/null 2>&1 || failed+=( "$p" )
  done
  if [[ ${#failed[@]} -gt 0 ]]; then warn "No se pudieron instalar: ${failed[*]}"; fi
  return 0
}

# ----------------------------------------------------------- perfiles
install_tools() {
  info "Instalando herramientas (perfil: $PROFILE)..."
  local ESSENTIAL=() EXTRA=() SECURITY=()

  case "$FAMILY" in
    debian)
      ESSENTIAL=(
        git curl wget tmux zsh fzf ripgrep jq htop vim neovim less file procps
        python3 python3-pip python3-venv pipx gcc make
        nmap netcat-openbsd tcpdump arp-scan rlwrap proxychains4
        whois libimage-exiftool-perl steghide
        net-tools dnsutils iproute2 traceroute unzip
      )
      EXTRA=(
        masscan wireshark-common
        ffuf gobuster dirb sqlmap nikto whatweb
        theharvester recon-ng dnsrecon dnsenum
        john hashcat hydra gpg
        binwalk foremost sleuthkit bettercap
      )
      SECURITY=( metasploit-framework exploitdb searchsploit wpscan )
      if [[ "$DISTRO_ID" == "kali" || "$DISTRO_ID" == "parrot" ]]; then
        [[ "$PROFILE" == "complete" ]] || SECURITY=()
      else
        SECURITY=()
      fi ;;
    arch)
      ESSENTIAL=(
        git curl wget tmux zsh fzf ripgrep jq htop vim neovim less file procps-ng
        python python-pip python-pipx gcc make
        nmap openbsd-netcat tcpdump arp-scan rlwrap proxychains-ng
        whois perl-image-exiftool steghide
        net-tools bind-tools iproute2 traceroute unzip
      )
      EXTRA=(
        masscan wireshark-cli
        ffuf gobuster dirb sqlmap nikto whatweb
        theharvester recon-ng dnsrecon dnsenum
        john hashcat hydra gnupg
        binwalk foremost sleuthkit bettercap
      )
      SECURITY=( metasploit exploitdb )
      if [[ "$DISTRO_ID" != "arch" && "$DISTRO_ID" != "blackarch" ]] || [[ "$PROFILE" != "complete" ]]; then
        SECURITY=()
      fi ;;
    fedora)
      ESSENTIAL=(
        git curl wget tmux zsh fzf ripgrep jq htop vim-enhanced neovim less file procps-ng
        util-linux-user python3 python3-pip pipx gcc make
        nmap nmap-ncat tcpdump arp-scan rlwrap proxychains-ng
        whois perl-Image-ExifTool steghide
        net-tools bind-utils iproute traceroute unzip
      )
      EXTRA=(
        masscan wireshark-cli
        gobuster sqlmap nikto
        john hashcat hydra gnupg2
        binwalk foremost sleuthkit bettercap
      )
      SECURITY=() ;;
    *) fail "Familia no soportada: $FAMILY" ;;
  esac

  local PACKAGES=( "${ESSENTIAL[@]}" )
  if [[ "$PROFILE" == "complete" ]]; then
    PACKAGES+=( "${EXTRA[@]}" )
    [[ ${#SECURITY[@]} -gt 0 ]] && PACKAGES+=( "${SECURITY[@]}" )
  fi
  install_pkgs "${PACKAGES[@]}"

  info "Instalando herramientas Python aisladas (pipx)..."
  if command -v pipx >/dev/null 2>&1; then
    run_user pipx install sherlock-project || warn "pipx: no se pudo instalar sherlock-project"
    if [[ "$PROFILE" == "complete" ]]; then
      run_user pipx install volatility3 || warn "pipx: no se pudo instalar volatility3"
    fi
    run_user pipx ensurepath >/dev/null 2>&1 || true
  else
    warn "pipx no disponible; omitiendo sherlock/volatility3"
  fi
}

# ----------------------------------------------------------- entorno gráfico
pick_terminal() {
  TERM_BIN="foot"
  if [[ "$IS_VM" -eq 0 && "$IS_CONTAINER" -eq 0 ]] && command -v alacritty >/dev/null 2>&1; then
    local v; v="$(alacritty --version 2>/dev/null | awk '{print $2}')"
    if [[ -n "$v" && "$(printf '%s\n0.13.0\n' "$v" | sort -V | head -1)" == "0.13.0" ]]; then
      TERM_BIN="alacritty"
    fi
  fi
  info "Terminal para sway: $TERM_BIN"
}

install_fonts() {
  info "Instalando JetBrainsMono Nerd Font..."
  if command -v fc-list >/dev/null 2>&1 && fc-list 2>/dev/null | grep -qi "JetBrainsMono Nerd"; then
    ok "Fuente ya presente"; return 0
  fi
  local tmp; tmp="$(mktemp -d)"; chmod 755 "$tmp"
  if curl -fsSL -o "$tmp/jb.zip" \
       https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.zip \
     && unzip -qo "$tmp/jb.zip" '*.ttf' -d "$tmp/f"; then
    chmod -R a+rX "$tmp"
    local dir="$HOME_DIR/.local/share/fonts/JetBrainsMonoNerd"
    run_user mkdir -p "$dir"
    run_user cp "$tmp"/f/*.ttf "$dir/"
    run_user fc-cache -f "$dir" 2>/dev/null || true
    ok "Fuente instalada en $dir"
  else
    warn "No se pudo instalar la Nerd Font (agnoster mostrará glifos rotos)"
  fi
  rm -rf "$tmp"
}

install_wm() {
  info "Instalando sway + waybar + terminal + lanzador..."
  if [[ "$IS_CONTAINER" -eq 1 ]]; then
    warn "Estás en un contenedor: sway se instala pero NO arrancará sin servidor Wayland/DRM."
  fi
  case "$FAMILY" in
    debian)
      install_pkgs sway waybar alacritty foot wofi mako-notifier grim slurp \
        swaybg swaylock swayidle playerctl brightnessctl \
        adwaita-icon-theme papirus-icon-theme gnome-themes-extra libglib2.0-bin xz-utils \
        xdg-desktop-portal-wlr wl-clipboard xwayland fontconfig unzip \
        pipewire pipewire-pulse wireplumber pavucontrol libnotify-bin ;;
    arch)
      install_pkgs sway waybar alacritty foot wofi mako grim slurp \
        swaybg swaylock swayidle playerctl brightnessctl \
	adwaita-icon-theme papirus-icon-theme gnome-themes-extra glib2 xz \
        xdg-desktop-portal-wlr wl-clipboard xorg-xwayland fontconfig unzip \
        pipewire pipewire-pulse wireplumber pavucontrol libnotify ;;
    fedora)
      install_pkgs sway waybar alacritty foot wofi mako grim slurp \
        swaybg swaylock swayidle playerctl brightnessctl \
	adwaita-cursor-theme adwaita-icon-theme papirus-icon-theme gnome-themes-extra glib2 xz \
        xdg-desktop-portal-wlr wl-clipboard xorg-x11-server-Xwayland fontconfig unzip \
        pipewire pipewire-pulseaudio wireplumber pavucontrol libnotify ;;
  esac
  install_fonts
}

# ------------------------------------------------------------- zsh / oh-my-zsh
install_zsh() {
  info "Configurando zsh + oh-my-zsh + plugins..."
  $SUDO chsh -s "$(command -v zsh)" "$OWN" || warn "No se pudo cambiar shell (chsh)"

  [[ -d "$HOME_DIR/.oh-my-zsh" ]] || \
    run_user git clone --depth=1 https://github.com/ohmyzsh/ohmyzsh.git "$HOME_DIR/.oh-my-zsh" || \
    warn "No se pudo clonar oh-my-zsh"

  local P="$HOME_DIR/.oh-my-zsh/custom/plugins" r
  run_user mkdir -p "$P"
  for r in zsh-autosuggestions zsh-syntax-highlighting; do
    [[ -d "$P/$r" ]] || run_user git clone --depth=1 "https://github.com/zsh-users/$r" "$P/$r" || \
      warn "No se pudo clonar $r"
  done
}

# ------------------------------------------------------------- dotfiles
install_dotfiles() {
  info "Instalando dotfiles (CLI$( [[ "$GUI_MODE" == "gui" ]] && echo ' + sway'))..."
  run_user mkdir -p "$HOME_DIR/.local/bin" "$HOME_DIR/notes"

  # ---------------- zsh ----------------
  write_cfg "$HOME_DIR/.zshrc" <<'EOF'
export LANG="${LANG:-C.UTF-8}"
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="agnoster"
plugins=(git z sudo zsh-autosuggestions zsh-syntax-highlighting)
source $ZSH/oh-my-zsh.sh

HISTSIZE=50000; SAVEHIST=50000
setopt SHARE_HISTORY HIST_IGNORE_DUPS HIST_IGNORE_SPACE AUTO_CD
ZSH_AUTOSUGGEST_STRATEGY=(history completion)
bindkey '^ ' autosuggest-accept

for f in /usr/share/doc/fzf/examples/key-bindings.zsh /usr/share/fzf/key-bindings.zsh /usr/share/fzf/shell/key-bindings.zsh; do
  [[ -r $f ]] && source $f
done
for f in /usr/share/doc/fzf/examples/completion.zsh /usr/share/fzf/completion.zsh; do
  [[ -r $f ]] && source $f
done
export FZF_DEFAULT_OPTS="--height 40% --layout=reverse --border"

if command -v eza >/dev/null 2>&1; then
  alias ll="eza -lah --icons --group-directories-first"
  alias lt="eza --tree --level=2 --icons"
  alias l="eza -1 --icons"
else
  alias ll="ls -lah --color=auto"; alias lt="ls -R | less"; alias l="ls -1"
fi
if command -v bat >/dev/null 2>&1; then alias cat="bat --paging=never"
elif command -v batcat >/dev/null 2>&1; then alias cat="batcat --paging=never"; fi

alias ipa="ip -c a"
alias ns="sudo ss -tulpn"
alias scan="nmap -sC -sV"
alias listen="rlwrap nc -lvnp"
alias proxy="proxychains4 -q"
alias myip="ip -br a"
alias serve="python3 -m http.server 8000"
alias ops="cb-start"

export PATH="$HOME/.local/bin:$PATH"
export EDITOR=nvim
EOF

  # ---------------- zprofile (solo GUI) ----------------
  if [[ "$GUI_MODE" == "gui" ]]; then
    write_cfg "$HOME_DIR/.zprofile" <<'EOF'
export XDG_CURRENT_DESKTOP=sway
export XDG_SESSION_TYPE=wayland
export MOZ_ENABLE_WAYLAND=1
export QT_QPA_PLATFORM=wayland
export SDL_VIDEODRIVER=wayland
export _JAVA_AWT_WM_NONREPARENTING=1
__VMVARS__
# arranca sway al loguearte en tty1 (si no hay otra sesión gráfica)
if [[ -z "${WAYLAND_DISPLAY:-}" && -z "${DISPLAY:-}" && "${XDG_VTNR:-}" == "1" ]] \
   && command -v sway >/dev/null 2>&1; then
  exec sway
fi
EOF
    if [[ "$IS_VM" -eq 1 ]]; then
      run_user sed -i 's|^__VMVARS__$|# VM: render por software y cursor por software\nexport WLR_NO_HARDWARE_CURSORS=1\nexport WLR_RENDERER_ALLOW_SOFTWARE=1|' "$HOME_DIR/.zprofile"
    else
      run_user sed -i '/^__VMVARS__$/d' "$HOME_DIR/.zprofile"
    fi
  fi

  # ---------------- tmux ----------------
  write_cfg "$HOME_DIR/.tmux.conf" <<'EOF'
set -g default-shell /usr/bin/zsh
set -g default-terminal "tmux-256color"
set -as terminal-features ",*:RGB"
set -g mouse on
set -g history-limit 50000
set -g base-index 1
setw -g pane-base-index 1
set -g renumber-windows on
set -g escape-time 10
set -g focus-events on
set -g mode-keys vi
set -s set-clipboard on

unbind C-b
set -g prefix C-a
bind C-a send-prefix

bind | split-window -h -c "#{pane_current_path}"
bind - split-window -v -c "#{pane_current_path}"
bind c new-window -c "#{pane_current_path}"
bind x kill-pane
bind r source-file ~/.tmux.conf \; display "recargado"

bind -n M-h select-pane -L
bind -n M-j select-pane -D
bind -n M-k select-pane -U
bind -n M-l select-pane -R
bind -r H resize-pane -L 5
bind -r J resize-pane -D 5
bind -r K resize-pane -U 5
bind -r L resize-pane -R 5
bind -n M-n next-window
bind -n M-p previous-window
bind -n M-1 select-window -t 1
bind -n M-2 select-window -t 2
bind -n M-3 select-window -t 3
bind -n M-4 select-window -t 4
bind -n M-5 select-window -t 5
bind -n M-z resize-pane -Z

bind -T copy-mode-vi v send -X begin-selection
if-shell 'command -v wl-copy' \
  'bind -T copy-mode-vi y send -X copy-pipe-and-cancel "wl-copy"'

set -g status-position top
set -g status-style "bg=default,fg=#c9d1d9"
set -g status-left "#[fg=#0d1117,bg=#7aa2f7,bold]  #S #[default] "
set -g status-right "#[fg=#8b949e]%a %d %b  %H:%M "
setw -g window-status-format " #I:#W "
setw -g window-status-current-format "#[fg=#0d1117,bg=#7aa2f7,bold] #I:#W "
set -g pane-border-style "fg=#30363d"
set -g pane-active-border-style "fg=#7aa2f7"
set -g message-style "bg=#161b22,fg=#7aa2f7"
EOF

  write_cfg "$HOME_DIR/.local/bin/cb-start" <<'EOF'
#!/usr/bin/env bash
# Sesión de trabajo lista: cb-start [nombre]
S="${1:-ops}"
mkdir -p "$HOME/notes"
tmux has-session -t "$S" 2>/dev/null && exec tmux attach -t "$S"
tmux new-session  -d -s "$S" -n recon
tmux new-window   -t "$S" -n scan
tmux new-window   -t "$S" -n listen
tmux new-window   -t "$S" -n notes "nvim $HOME/notes/$S.md"
tmux split-window -h -t "$S":recon
tmux select-window -t "$S":1
exec tmux attach -t "$S"
EOF
  run_user chmod +x "$HOME_DIR/.local/bin/cb-start"

  # ---------------- neovim ----------------
  write_cfg "$HOME_DIR/.config/nvim/init.vim" <<'EOF'
let mapleader = " "
set number relativenumber
set expandtab shiftwidth=2 tabstop=2 smartindent
set termguicolors mouse=a ignorecase smartcase
set undofile scrolloff=8 signcolumn=yes cursorline
set splitright splitbelow
set clipboard=unnamedplus
syntax on
silent! colorscheme habamax
highlight Normal guibg=NONE ctermbg=NONE
highlight NormalFloat guibg=NONE
nnoremap <C-h> <C-w>h
nnoremap <C-j> <C-w>j
nnoremap <C-k> <C-w>k
nnoremap <C-l> <C-w>l
nnoremap <leader>w :w<CR>
nnoremap <leader>q :q<CR>
nnoremap <leader>v :vsplit<CR>
nnoremap <leader>s :split<CR>
nnoremap <Esc> :nohlsearch<CR>
EOF

  # ---------------- GUI (sway) ----------------
  if [[ "$GUI_MODE" == "gui" ]]; then
    pick_terminal
    local SWAYCFG="$HOME_DIR/.config/sway/config"

    write_cfg "$SWAYCFG" <<'EOF'
# ===== CYBERBOX — sway (tiling por teclado) =====
set $mod Mod4
set $term __TERM__
set $menu wofi --show drun,run
set $lock swaylock -f -c 0d1117

font pango:JetBrainsMono Nerd Font 10
floating_modifier $mod normal

# ---------- apariencia ----------
default_border pixel 2
default_floating_border pixel 2
hide_edge_borders smart
gaps inner 8
gaps outer 2
focus_follows_mouse yes

#                       borde    fondo    texto    indicador hijo
client.focused          #7aa2f7  #0d1117  #c9d1d9  #7aa2f7   #7aa2f7
client.focused_inactive #30363d  #0d1117  #8b949e  #30363d   #30363d
client.unfocused        #21262d  #0d1117  #6e7681  #21262d   #21262d
client.urgent           #f85149  #0d1117  #ffffff  #f85149   #f85149

# transparencia: terminales la manejan ellas (texto nítido); el resto aquí
for_window [app_id=".*"] opacity 0.94
for_window [class=".*"]  opacity 0.94
for_window [app_id="^(Alacritty|alacritty|foot)$"] opacity 1.0
for_window [app_id="^(firefox|mpv|vlc|chromium)$"] opacity 1.0
for_window [class="^(firefox|Chromium|Google-chrome|vlc|mpv)$"] opacity 1.0

for_window [app_id="pavucontrol"] floating enable
for_window [window_role="pop-up"] floating enable
for_window [window_type="dialog"] floating enable

# fondo (para imagen: output * bg ~/Pictures/wall.jpg fill)
output * bg #0d1117 solid_color

# ---------- entrada ----------
input type:keyboard {
  xkb_layout __KB__
  repeat_delay 250
  repeat_rate 40
}
input type:touchpad {
  tap enabled
  natural_scroll enabled
  dwt enabled
}

# ---------- apps ----------
bindsym $mod+Return exec $term
bindsym $mod+d exec $menu
bindsym $mod+Escape exec $lock

# ---------- abrir / cerrar ----------
bindsym $mod+q kill
bindsym $mod+Shift+q kill
bindsym $mod+Shift+r reload
bindsym $mod+Shift+e exec swaynag -t warning -m '¿Salir de sway?' -B 'Sí' 'swaymsg exit'

# ---------- foco ----------
bindsym $mod+h focus left
bindsym $mod+j focus down
bindsym $mod+k focus up
bindsym $mod+l focus right
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right
bindsym $mod+a focus parent
bindsym $mod+Tab workspace back_and_forth
bindsym $mod+bracketright workspace next
bindsym $mod+bracketleft workspace prev

# ---------- mover ventanas ----------
bindsym $mod+Shift+h move left
bindsym $mod+Shift+j move down
bindsym $mod+Shift+k move up
bindsym $mod+Shift+l move right
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

# ---------- layouts ----------
bindsym $mod+b splith
bindsym $mod+v splitv
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+e layout toggle split
bindsym $mod+f fullscreen toggle
bindsym $mod+Shift+space floating toggle
bindsym $mod+space focus mode_toggle
bindsym $mod+Shift+minus move scratchpad
bindsym $mod+minus scratchpad show

# ---------- redimensionar ----------
mode "resize" {
  bindsym h resize shrink width 40px
  bindsym j resize grow height 40px
  bindsym k resize shrink height 40px
  bindsym l resize grow width 40px
  bindsym Left resize shrink width 40px
  bindsym Down resize grow height 40px
  bindsym Up resize shrink height 40px
  bindsym Right resize grow width 40px
  bindsym Return mode "default"
  bindsym Escape mode "default"
}
bindsym $mod+r mode "resize"

# ---------- capturas ----------
bindsym Print exec sh -c 'grim - | wl-copy'
bindsym $mod+Shift+s exec sh -c 'grim -g "$(slurp)" - | wl-copy'
bindsym $mod+Ctrl+s exec sh -c 'mkdir -p ~/Pictures && grim -g "$(slurp)" ~/Pictures/shot-$(date +%F_%H-%M-%S).png'

# ---------- multimedia ----------
bindsym XF86AudioRaiseVolume exec wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+
bindsym XF86AudioLowerVolume exec wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-
bindsym XF86AudioMute exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle
bindsym XF86MonBrightnessUp exec brightnessctl set +5%
bindsym XF86MonBrightnessDown exec brightnessctl set 5%-
bindsym XF86AudioPlay exec playerctl play-pause
bindsym XF86AudioNext exec playerctl next
bindsym XF86AudioPrev exec playerctl previous

# ---------- barra ----------
bar {
  swaybar_command waybar
}

# ---------- autostart ----------
exec dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP=sway
exec mako
exec swayidle -w \
  timeout 300 '$lock' \
  timeout 600 'swaymsg "output * power off"' \
    resume 'swaymsg "output * power on"' \
  before-sleep '$lock'

# ---------- workspaces 1-9 ----------
EOF
    local i
    for i in 1 2 3 4 5 6 7 8 9; do
      printf 'bindsym $mod+%s workspace number %s\nbindsym $mod+Shift+%s move container to workspace number %s\n' \
        "$i" "$i" "$i" "$i"
    done | run_user tee -a "$SWAYCFG" >/dev/null
    printf '\ninclude /etc/sway/config.d/*\n' | run_user tee -a "$SWAYCFG" >/dev/null
    run_user sed -i "s|__TERM__|$TERM_BIN|; s|__KB__|$KB_LAYOUT|" "$SWAYCFG"

    write_cfg "$HOME_DIR/.config/waybar/config" <<'EOF'
{
  "layer": "top",
  "position": "top",
  "height": 32,
  "spacing": 4,
  "modules-left": ["sway/workspaces", "sway/mode"],
  "modules-center": ["clock"],
  "modules-right": ["cpu", "memory", "network", "pulseaudio", "battery", "tray"],
  "sway/workspaces": { "disable-scroll": true, "all-outputs": true },
  "clock": { "format": "{:%a %d %b  %H:%M}", "tooltip-format": "{:%Y-%m-%d}" },
  "cpu": { "format": "CPU {usage}%", "interval": 3 },
  "memory": { "format": "RAM {percentage}%", "interval": 5 },
  "network": {
    "format-ethernet": "ETH {ipaddr}",
    "format-wifi": "WIFI {essid} {signalStrength}%",
    "format-disconnected": "sin red",
    "tooltip-format": "{ifname} {ipaddr}/{cidr} gw {gwaddr}"
  },
  "pulseaudio": { "format": "VOL {volume}%", "format-muted": "MUTE", "on-click": "pavucontrol" },
  "battery": { "format": "BAT {capacity}%", "states": { "warning": 30, "critical": 15 } },
  "tray": { "spacing": 8 }
}
EOF

    write_cfg "$HOME_DIR/.config/waybar/style.css" <<'EOF'
* { font-family: "JetBrainsMono Nerd Font", monospace; font-size: 13px;
    border: none; border-radius: 0; min-height: 0; }
window#waybar { background: rgba(13,17,23,0.75); color: #c9d1d9;
    border-bottom: 2px solid rgba(122,162,247,0.5); }
#workspaces button { padding: 0 10px; margin: 3px 2px; color: #8b949e;
    background: transparent; border-radius: 6px; }
#workspaces button:hover { background: rgba(122,162,247,0.2); }
#workspaces button.focused { color: #0d1117; background: #7aa2f7; }
#workspaces button.urgent { background: #f85149; color: #fff; }
#clock, #cpu, #memory, #network, #pulseaudio, #battery, #tray, #mode { padding: 0 10px; }
#mode { background: #d29922; color: #0d1117; border-radius: 6px; }
#network.disconnected { color: #f85149; }
#pulseaudio.muted { color: #8b949e; }
#battery.warning { color: #d29922; }
#battery.critical { color: #f85149; }
EOF

    write_cfg "$HOME_DIR/.config/alacritty/alacritty.toml" <<'EOF'
[window]
opacity = 0.90
padding = { x = 8, y = 6 }

[font]
size = 12.0
[font.normal]
family = "JetBrainsMono Nerd Font"

[scrolling]
history = 10000

[colors.primary]
background = "#0d1117"
foreground = "#c9d1d9"

[colors.normal]
black = "#161b22"
red = "#f85149"
green = "#3fb950"
yellow = "#d29922"
blue = "#7aa2f7"
magenta = "#bb9af7"
cyan = "#7dcfff"
white = "#c9d1d9"
EOF

    write_cfg "$HOME_DIR/.config/foot/foot.ini" <<'EOF'
[main]
font=JetBrainsMono Nerd Font:size=12
pad=8x6

[scrollback]
lines=10000

[colors]
alpha=0.90
background=0d1117
foreground=c9d1d9
EOF

    write_cfg "$HOME_DIR/.config/wofi/config" <<'EOF'
width=520
height=360
location=center
prompt=Ejecutar
insensitive=true
allow_images=true
no_actions=true
EOF

    write_cfg "$HOME_DIR/.config/wofi/style.css" <<'EOF'
window { background-color: rgba(13,17,23,0.92); border: 2px solid #7aa2f7;
  border-radius: 12px; font-family: "JetBrainsMono Nerd Font"; font-size: 14px; }
#input { margin: 8px; padding: 8px; border: none; border-radius: 8px;
  background-color: #161b22; color: #c9d1d9; }
#entry { padding: 6px; }
#entry:selected { background-color: #7aa2f7; border-radius: 8px; }
#text { color: #c9d1d9; margin-left: 6px; }
#entry:selected #text { color: #0d1117; }
EOF

    write_cfg "$HOME_DIR/.config/mako/config" <<'EOF'
font=JetBrainsMono Nerd Font 10
background-color=#0d1117e6
text-color=#c9d1d9
border-color=#7aa2f7
border-size=2
border-radius=8
padding=10
margin=10
default-timeout=5000
EOF
  fi

  ok "Dotfiles instalados en $HOME_DIR (respaldos previos: *.cyberbox.bak)"
}

# ------------------------------------------------------------- ejecución
main() {
  parse_args "$@"
  check_priv
  resolve_user
  detect_env
  detect_distro
  resolve_distro

  [[ -n "$PROFILE" ]]  || ask_profile
  [[ -n "$GUI_MODE" ]] || ask_gui

  echo
  info "Resumen del plan:"
  info "  - Distro  : $DISTRO_ID ($FAMILY)"
  info "  - Perfil  : $PROFILE"
  info "  - Entorno : $GUI_MODE"
  info "  - Usuario : $OWN ($HOME_DIR)"
  echo

  install_repos
  ensure_basics
  install_tools
  install_zsh
  if [[ "$GUI_MODE" == "gui" ]]; then install_wm; fi
  install_dotfiles
  install_theme_cli                                  # tema CLI (siempre)
  if [[ "$GUI_MODE" == "gui" ]]; then install_gui_theme; fi

  echo
  ok "CYBERBOX aprovisionado."
  echo
  if [[ "$GUI_MODE" == "gui" ]]; then
    echo "  - Cierra sesión y entra por tty1: sway arranca solo (o ejecuta 'sway')"
    echo "  - Terminal: Super+Enter | Lanzador: Super+d | Cerrar: Super+q"
  else
    echo "  - CLI: abre 'zsh' (o reinicia sesión) y usa 'cb-start' para tu sesión tmux"
  fi
  echo
}

# ============================================================ TEMA (Catppuccin Mocha)
CURSOR_THEME="Adwaita"

install_cursor() {
  info "Instalando tema de cursor..."
  local d="$HOME_DIR/.local/share/icons"
  if [[ -d "$d/Bibata-Modern-Classic" ]]; then CURSOR_THEME="Bibata-Modern-Classic"; return 0; fi
  local tmp; tmp="$(mktemp -d)"; chmod 755 "$tmp"
  if curl -fsSL -o "$tmp/b.tar.xz" \
       https://github.com/ful1e5/Bibata_Cursor/releases/latest/download/Bibata-Modern-Classic.tar.xz \
     && tar -xf "$tmp/b.tar.xz" -C "$tmp" && [[ -d "$tmp/Bibata-Modern-Classic" ]]; then
    chmod -R a+rX "$tmp"
    run_user mkdir -p "$d"
    run_user cp -r "$tmp/Bibata-Modern-Classic" "$d/"
    CURSOR_THEME="Bibata-Modern-Classic"
    ok "Cursor: $CURSOR_THEME"
  else
    warn "No se pudo bajar Bibata; usando Adwaita (paquete adwaita-icon-theme)"
  fi
  rm -rf "$tmp"
}

install_gtk_theme() {
  info "Configurando GTK (oscuro + iconos + cursor)..."
  local gtk="[Settings]
gtk-theme-name=Adwaita-dark
gtk-icon-theme-name=Papirus-Dark
gtk-cursor-theme-name=$CURSOR_THEME
gtk-cursor-theme-size=24
gtk-application-prefer-dark-theme=1
gtk-font-name=Sans 10"
  printf '%s\n' "$gtk" | write_cfg "$HOME_DIR/.config/gtk-3.0/settings.ini"
  printf '%s\n' "$gtk" | write_cfg "$HOME_DIR/.config/gtk-4.0/settings.ini"
  write_cfg "$HOME_DIR/.gtkrc-2.0" <<EOF
gtk-theme-name="Adwaita-dark"
gtk-icon-theme-name="Papirus-Dark"
gtk-cursor-theme-name="$CURSOR_THEME"
gtk-cursor-theme-size=24
EOF
  # cursor por defecto para XWayland / apps que leen ~/.icons/default
  write_cfg "$HOME_DIR/.icons/default/index.theme" <<EOF
[Icon Theme]
Name=Default
Inherits=$CURSOR_THEME
EOF
}

install_wallpaper() {
  info "Generando wallpaper..."
  WALL_PATH="$HOME_DIR/.local/share/backgrounds/cyberbox.png"
  run_user mkdir -p "$(dirname "$WALL_PATH")"
  if run_user python3 - "$WALL_PATH" <<'PY'
import sys, zlib, struct
W, H = 1920, 1080
c1, c2, glow = (0x1e,0x1e,0x2e), (0x11,0x11,0x1b), (0xcb,0xa6,0xf7)
raw = bytearray()
for y in range(H):
    raw.append(0)
    for x in range(W):
        t = (x / W + y / H) / 2
        r = [c1[i] + (c2[i] - c1[i]) * t for i in range(3)]
        dx, dy = (x - W * 0.78) / W, (y - H * 0.28) / H
        d = min(1.0, (dx * dx + dy * dy) ** 0.5 * 2.4)
        k = (1 - d) * 0.14
        raw += bytes(int(r[i] + (glow[i] - r[i]) * k) for i in range(3))
def chunk(t, d):
    c = struct.pack(">I", len(d)) + t + d
    return c + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0)) \
      + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
  then ok "Wallpaper en $WALL_PATH"; else WALL_PATH=""; warn "No se pudo generar wallpaper (color sólido)"; fi
}

# variables de sesión ANTES del 'exec sway' en ~/.zprofile
set_session_env() {
  local zp="$HOME_DIR/.zprofile"
  [[ -f "$zp" ]] || return 0
  run_user sed -i -E '/^export (WLR_[A-Z_]+|XCURSOR_(THEME|SIZE))=/d' "$zp"
  local ins="export XCURSOR_THEME=$CURSOR_THEME\nexport XCURSOR_SIZE=24"
  if [[ "$IS_VM" -eq 1 ]]; then
    ins="$ins\nexport WLR_RENDERER=pixman\nexport WLR_NO_HARDWARE_CURSORS=1"
  fi
  run_user sed -i "/^export XDG_SESSION_TYPE=wayland\$/a $ins" "$zp"
}

# tema para CLI (se aplica siempre): tmux, fzf, nvim
install_theme_cli() {
  info "Aplicando tema Catppuccin Mocha a CLI (tmux, fzf, nvim)..."
  run_user sed -i 's/#7aa2f7/#b4befe/g; s/#0d1117/#1e1e2e/g; s/#c9d1d9/#cdd6f4/g; s/#30363d/#45475a/g; s/#161b22/#313244/g; s/#8b949e/#a6adc8/g' \
    "$HOME_DIR/.tmux.conf" 2>/dev/null || true

  if ! grep -q 'cyberbox-theme' "$HOME_DIR/.zshrc" 2>/dev/null; then
    run_user tee -a "$HOME_DIR/.zshrc" >/dev/null <<'EOF'

# cyberbox-theme: Catppuccin Mocha para fzf
export FZF_DEFAULT_OPTS="$FZF_DEFAULT_OPTS \
--color=bg+:#313244,bg:#1e1e2e,spinner:#f5e0dc,hl:#f38ba8 \
--color=fg:#cdd6f4,header:#f38ba8,info:#cba6f7,pointer:#f5e0dc \
--color=marker:#b4befe,fg+:#cdd6f4,prompt:#cba6f7,hl+:#f38ba8"
EOF
  fi

  local nv="$HOME_DIR/.local/share/nvim/site/pack/themes/start/catppuccin"
  [[ -d "$nv" ]] || run_user git clone --depth=1 https://github.com/catppuccin/nvim "$nv" \
    || warn "No se pudo clonar catppuccin/nvim (se queda habamax)"
  if ! grep -q 'catppuccin-mocha' "$HOME_DIR/.config/nvim/init.vim" 2>/dev/null; then
    run_user tee -a "$HOME_DIR/.config/nvim/init.vim" >/dev/null <<'EOF'
silent! lua require("catppuccin").setup({ transparent_background = true })
silent! colorscheme catppuccin-mocha
EOF
  fi
}

# configs GUI (sway, waybar, terminales, wofi, mako, swaylock)
install_gui_dotfiles() {
  pick_terminal
  local SWAYCFG="$HOME_DIR/.config/sway/config"

  write_cfg "$SWAYCFG" <<'EOF'
# ===== CYBERBOX — sway · Catppuccin Mocha =====
set $mod Mod4
set $term __TERM__
set $menu wofi --show drun
set $lock swaylock -f

font pango:JetBrainsMono Nerd Font 10
floating_modifier $mod normal

# ---------- apariencia ----------
default_border pixel 2
default_floating_border pixel 2
smart_borders on
hide_edge_borders smart
gaps inner 10
gaps outer 4
focus_follows_mouse yes

#                       borde    fondo    texto    indicador hijo
client.focused          #b4befe  #1e1e2e  #cdd6f4  #f5e0dc   #b4befe
client.focused_inactive #6c7086  #1e1e2e  #cdd6f4  #6c7086   #45475a
client.unfocused        #313244  #1e1e2e  #a6adc8  #313244   #313244
client.urgent           #fab387  #1e1e2e  #fab387  #fab387   #fab387
client.placeholder      #1e1e2e  #1e1e2e  #cdd6f4  #1e1e2e   #1e1e2e
client.background       #1e1e2e

# transparencia (terminales la manejan ellas; navegador/video opacos)
for_window [app_id=".*"] opacity 0.94
for_window [class=".*"]  opacity 0.94
for_window [app_id="^(Alacritty|alacritty|foot)$"] opacity 1.0
for_window [app_id="^(firefox|mpv|vlc|chromium)$"] opacity 1.0
for_window [class="^(firefox|Chromium|Google-chrome|vlc|mpv)$"] opacity 1.0
for_window [app_id="pavucontrol"] floating enable
for_window [window_role="pop-up"] floating enable
for_window [window_type="dialog"] floating enable

__WALL__

# ---------- cursor (visible en apps GTK/Firefox/XWayland) ----------
seat seat0 xcursor_theme __CURSOR__ 24
seat * hide_cursor when-typing enable

# ---------- entrada ----------
input type:keyboard {
  xkb_layout __KB__
  repeat_delay 250
  repeat_rate 40
}
input type:touchpad {
  tap enabled
  natural_scroll enabled
  dwt enabled
}

# ---------- apps ----------
bindsym $mod+Return exec $term
bindsym $mod+d exec $menu
bindsym $mod+Escape exec $lock

# ---------- abrir / cerrar ----------
bindsym $mod+q kill
bindsym $mod+Shift+q kill
bindsym $mod+Shift+r reload
bindsym $mod+Shift+e exec swaynag -t warning -m '¿Salir de sway?' -B 'Sí' 'swaymsg exit'

# ---------- foco ----------
bindsym $mod+h focus left
bindsym $mod+j focus down
bindsym $mod+k focus up
bindsym $mod+l focus right
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right
bindsym $mod+a focus parent
bindsym $mod+Tab workspace back_and_forth
bindsym $mod+bracketright workspace next
bindsym $mod+bracketleft workspace prev

# ---------- mover ----------
bindsym $mod+Shift+h move left
bindsym $mod+Shift+j move down
bindsym $mod+Shift+k move up
bindsym $mod+Shift+l move right
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

# ---------- layouts ----------
bindsym $mod+b splith
bindsym $mod+v splitv
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+e layout toggle split
bindsym $mod+f fullscreen toggle
bindsym $mod+Shift+space floating toggle
bindsym $mod+space focus mode_toggle
bindsym $mod+Shift+minus move scratchpad
bindsym $mod+minus scratchpad show

mode "resize" {
  bindsym h resize shrink width 40px
  bindsym j resize grow height 40px
  bindsym k resize shrink height 40px
  bindsym l resize grow width 40px
  bindsym Left resize shrink width 40px
  bindsym Down resize grow height 40px
  bindsym Up resize shrink height 40px
  bindsym Right resize grow width 40px
  bindsym Return mode "default"
  bindsym Escape mode "default"
}
bindsym $mod+r mode "resize"

# ---------- capturas ----------
bindsym Print exec sh -c 'grim - | wl-copy'
bindsym $mod+Shift+s exec sh -c 'grim -g "$(slurp)" - | wl-copy'
bindsym $mod+Ctrl+s exec sh -c 'mkdir -p ~/Pictures && grim -g "$(slurp)" ~/Pictures/shot-$(date +%F_%H-%M-%S).png'

# ---------- multimedia ----------
bindsym XF86AudioRaiseVolume exec wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+
bindsym XF86AudioLowerVolume exec wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-
bindsym XF86AudioMute exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle
bindsym XF86MonBrightnessUp exec brightnessctl set +5%
bindsym XF86MonBrightnessDown exec brightnessctl set 5%-
bindsym XF86AudioPlay exec playerctl play-pause
bindsym XF86AudioNext exec playerctl next
bindsym XF86AudioPrev exec playerctl previous

bar {
  swaybar_command waybar
}

# ---------- autostart ----------
exec dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP=sway
exec mako
exec_always {
  gsettings set org.gnome.desktop.interface gtk-theme 'Adwaita-dark'
  gsettings set org.gnome.desktop.interface icon-theme 'Papirus-Dark'
  gsettings set org.gnome.desktop.interface cursor-theme '__CURSOR__'
  gsettings set org.gnome.desktop.interface cursor-size 24
  gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'
}
exec swayidle -w \
  timeout 300 '$lock' \
  timeout 600 'swaymsg "output * power off"' \
    resume 'swaymsg "output * power on"' \
  before-sleep '$lock'

# ---------- workspaces 1-9 ----------
EOF
  local i
  for i in 1 2 3 4 5 6 7 8 9; do
    printf 'bindsym $mod+%s workspace number %s\nbindsym $mod+Shift+%s move container to workspace number %s\n' \
      "$i" "$i" "$i" "$i"
  done | run_user tee -a "$SWAYCFG" >/dev/null
  printf '\ninclude /etc/sway/config.d/*\n' | run_user tee -a "$SWAYCFG" >/dev/null

  local wall_line="output * bg #1e1e2e solid_color"
  [[ -n "${WALL_PATH:-}" ]] && wall_line="output * bg $WALL_PATH fill"
  run_user sed -i "s|__TERM__|$TERM_BIN|; s|__KB__|$KB_LAYOUT|; s|__CURSOR__|$CURSOR_THEME|g; s|__WALL__|$wall_line|" "$SWAYCFG"

  # ---------- waybar (píldoras flotantes) ----------
  write_cfg "$HOME_DIR/.config/waybar/config" <<'EOF'
{
  "layer": "top",
  "position": "top",
  "height": 34,
  "margin-top": 6,
  "margin-left": 10,
  "margin-right": 10,
  "spacing": 6,
  "modules-left": ["sway/workspaces", "sway/mode"],
  "modules-center": ["clock"],
  "modules-right": ["cpu", "memory", "network", "pulseaudio", "battery", "tray"],
  "sway/workspaces": { "disable-scroll": true, "all-outputs": true },
  "clock": { "format": "\uf017  {:%a %d %b  %H:%M}", "tooltip-format": "{:%Y-%m-%d}" },
  "cpu": { "format": "\uf2db  {usage}%", "interval": 3 },
  "memory": { "format": "\uf538  {percentage}%", "interval": 5 },
  "network": {
    "format-ethernet": "\uf0ac  {ipaddr}",
    "format-wifi": "\uf1eb  {essid} {signalStrength}%",
    "format-disconnected": "\uf071  sin red",
    "tooltip-format": "{ifname} {ipaddr}/{cidr} gw {gwaddr}"
  },
  "pulseaudio": {
    "format": "{icon}  {volume}%",
    "format-muted": "\uf026  mute",
    "format-icons": { "default": ["\uf027", "\uf028"] },
    "on-click": "pavucontrol"
  },
  "battery": {
    "format": "{icon}  {capacity}%",
    "format-icons": ["\uf244", "\uf243", "\uf242", "\uf241", "\uf240"],
    "states": { "warning": 30, "critical": 15 }
  },
  "tray": { "spacing": 8 }
}
EOF

  write_cfg "$HOME_DIR/.config/waybar/style.css" <<'EOF'
* { font-family: "JetBrainsMono Nerd Font", monospace; font-size: 13px;
    border: none; border-radius: 0; min-height: 0; }
window#waybar { background: transparent; color: #cdd6f4; }

#workspaces, #clock, #cpu, #memory, #network, #pulseaudio, #battery, #tray, #mode {
  background: rgba(30,30,46,0.85);
  border-radius: 12px;
  padding: 0 14px;
  margin: 0;
}
#workspaces { padding: 0 4px; }
#workspaces button { padding: 0 8px; margin: 4px 2px; color: #6c7086;
    background: transparent; border-radius: 8px; }
#workspaces button:hover { background: #313244; color: #cdd6f4; }
#workspaces button.focused { background: #b4befe; color: #1e1e2e; }
#workspaces button.urgent { background: #f38ba8; color: #1e1e2e; }

#clock { color: #b4befe; }
#cpu { color: #a6e3a1; }
#memory { color: #f9e2af; }
#network { color: #89b4fa; }
#pulseaudio { color: #cba6f7; }
#battery { color: #94e2d5; }
#mode { background: #fab387; color: #1e1e2e; }
#network.disconnected { color: #f38ba8; }
#pulseaudio.muted { color: #6c7086; }
#battery.warning { color: #fab387; }
#battery.critical { color: #f38ba8; }
EOF

  # ---------- terminales ----------
  write_cfg "$HOME_DIR/.config/alacritty/alacritty.toml" <<'EOF'
[window]
opacity = 0.92
padding = { x = 10, y = 8 }

[font]
size = 12.0
[font.normal]
family = "JetBrainsMono Nerd Font"

[scrolling]
history = 10000

[colors.primary]
background = "#1e1e2e"
foreground = "#cdd6f4"

[colors.cursor]
text = "#1e1e2e"
cursor = "#f5e0dc"

[colors.normal]
black = "#45475a"
red = "#f38ba8"
green = "#a6e3a1"
yellow = "#f9e2af"
blue = "#89b4fa"
magenta = "#f5c2e7"
cyan = "#94e2d5"
white = "#bac2de"

[colors.bright]
black = "#585b70"
red = "#f38ba8"
green = "#a6e3a1"
yellow = "#f9e2af"
blue = "#89b4fa"
magenta = "#f5c2e7"
cyan = "#94e2d5"
white = "#a6adc8"
EOF

  write_cfg "$HOME_DIR/.config/foot/foot.ini" <<'EOF'
[main]
font=JetBrainsMono Nerd Font:size=12
pad=10x8

[scrollback]
lines=10000

[colors]
alpha=0.92
background=1e1e2e
foreground=cdd6f4
regular0=45475a
regular1=f38ba8
regular2=a6e3a1
regular3=f9e2af
regular4=89b4fa
regular5=f5c2e7
regular6=94e2d5
regular7=bac2de
bright0=585b70
bright1=f38ba8
bright2=a6e3a1
bright3=f9e2af
bright4=89b4fa
bright5=f5c2e7
bright6=94e2d5
bright7=a6adc8
EOF

  # ---------- wofi / mako / swaylock ----------
  write_cfg "$HOME_DIR/.config/wofi/config" <<'EOF'
width=520
height=380
location=center
prompt=Buscar
insensitive=true
allow_images=true
image_size=24
no_actions=true
EOF

  write_cfg "$HOME_DIR/.config/wofi/style.css" <<'EOF'
window { background-color: rgba(30,30,46,0.92); border: 2px solid #b4befe;
  border-radius: 14px; font-family: "JetBrainsMono Nerd Font"; font-size: 14px; }
#input { margin: 10px; padding: 8px 12px; border: none; border-radius: 10px;
  background-color: #313244; color: #cdd6f4; }
#inner-box, #outer-box, #scroll { background: transparent; }
#entry { padding: 6px; margin: 0 6px; border-radius: 10px; }
#entry:selected { background-color: #b4befe; }
#text { color: #cdd6f4; margin-left: 8px; }
#entry:selected #text { color: #1e1e2e; }
EOF

  write_cfg "$HOME_DIR/.config/mako/config" <<'EOF'
font=JetBrainsMono Nerd Font 10
background-color=#1e1e2eee
text-color=#cdd6f4
border-color=#b4befe
progress-color=over #313244
border-size=2
border-radius=10
padding=12
margin=12
default-timeout=5000

[urgency=high]
border-color=#fab387
default-timeout=0
EOF

  write_cfg "$HOME_DIR/.config/swaylock/config" <<'EOF'
color=1e1e2e
font=JetBrainsMono Nerd Font
indicator-radius=90
indicator-thickness=8
inside-color=313244
ring-color=b4befe
line-color=00000000
text-color=cdd6f4
key-hl-color=a6e3a1
bs-hl-color=f38ba8
inside-wrong-color=f38ba8
ring-wrong-color=f38ba8
inside-ver-color=89b4fa
ring-ver-color=89b4fa
show-failed-attempts
EOF
  ok "Configuración gráfica Catppuccin Mocha instalada"
}

install_gui_theme() {
  install_cursor
  install_gtk_theme
  install_wallpaper
  install_gui_dotfiles
  set_session_env
}


main "$@"