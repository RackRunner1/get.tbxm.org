#!/usr/bin/env bash
set -euo pipefail

REPO="ToolsBoXCompany/ToolsBoXApp"
PKG_NAME="toolsboxapp"

UI_OPEN=0
UI_TTY=0
[ -t 1 ] && UI_TTY=1

TMP=""
SPINNER_PID=""
SPINNER_LABEL=""
SPINNER_WIDTH=0
MENU_STTY=""
MENU_CURSOR_HIDDEN=0
MENU_ACTIVE=0
MENU_LINES=0
SELECTED_INDEX=0
UPDATE=""
REINSTALL=""

sanitize_display() {
  LC_ALL=C tr -d '\000-\037\177'
}

ui_intro() {
  printf '┌  %s\n' "$(printf '%s' "$1" | sanitize_display)"
  UI_OPEN=1
}

ui_sep() {
  printf '│\n'
}

ui_step() {
  ui_sep
  printf '●  %s\n' "$(printf '%s' "$*" | sanitize_display)"
}

ui_success() {
  ui_sep
  printf '◇  %s\n' "$(printf '%s' "$*" | sanitize_display)"
}

ui_outro() {
  ui_sep
  printf '└  %s\n' "$(printf '%s' "$*" | sanitize_display)"
  UI_OPEN=0
}

ui_warn() {
  printf '│\n▲  %s\n' "$(printf '%s' "$*" | sanitize_display)" >&2
}

ui_failure() {
  local msg context
  msg="$(printf '%s' "$1" | sanitize_display)"
  context="$(printf '%s' "${2:-}" | sanitize_display)"
  printf '│\n■  %s\n│\n└  %s\n' "$msg" "$context" >&2
}

die() {
  spinner_abort
  menu_restore
  if [ "${UI_OPEN:-0}" -eq 1 ]; then
    ui_failure "$*" "${FAIL_CONTEXT:-Installation failed}"
  else
    printf 'install.sh: %s\n' "$(printf '%s' "$*" | sanitize_display)" >&2
  fi
  exit 1
}

spinner_abort() {
  if [ -n "${SPINNER_PID:-}" ]; then
    kill "$SPINNER_PID" 2>/dev/null || true
    wait "$SPINNER_PID" 2>/dev/null || true
    SPINNER_PID=""
    if [ "$UI_TTY" -eq 1 ]; then
      printf '\r\033[2K'
    fi
  fi
}

spinner_start() {
  SPINNER_LABEL="$(printf '%s' "$1" | sanitize_display)"
  if [ "$UI_TTY" -ne 1 ]; then
    ui_sep
    printf '●  %s\n' "$SPINNER_LABEL"
    return 0
  fi
  ui_sep
  SPINNER_WIDTH=$((3 + ${#SPINNER_LABEL} + 2))
  (
    frames=(◐ ◓ ◑ ◒)
    i=0
    while :; do
      printf '%s  %s' "${frames[$i]}" "$SPINNER_LABEL"
      sleep 0.08
      printf '\r%*s\r' "$SPINNER_WIDTH" ''
      i=$(( (i + 1) % 4 ))
    done
  ) &
  SPINNER_PID=$!
}

spinner_stop() {
  if [ -z "${SPINNER_PID:-}" ]; then
    return 0
  fi
  kill "$SPINNER_PID" 2>/dev/null || true
  wait "$SPINNER_PID" 2>/dev/null || true
  SPINNER_PID=""
  if [ "$UI_TTY" -eq 1 ]; then
    printf '\r\033[2K●  %s\n' "$SPINNER_LABEL"
  fi
}

menu_restore() {
  # Keep MENU_STTY: bash's `read -n`/`-s` snapshots the terminal state when it
  # starts and re-applies that snapshot when the builtin unwinds. On Ctrl+C,
  # that re-apply can happen *after* this function, which re-disables echo and
  # leaves the user typing blind. The EXIT trap (cleanup) therefore re-applies
  # MENU_STTY one last time to guarantee a usable terminal. Clearing it here
  # would make that final restore a no-op.
  if [ -n "${MENU_STTY:-}" ]; then
    stty "$MENU_STTY" </dev/tty 2>/dev/null || true
  fi
  if [ "${MENU_CURSOR_HIDDEN:-0}" -eq 1 ]; then
    printf '\033[?25h'
    MENU_CURSOR_HIDDEN=0
  fi
  MENU_ACTIVE=0
}

menu_interrupt() {
  local code="${1:-130}"
  if [ "${MENU_ACTIVE:-0}" -eq 1 ]; then
    menu_restore
    printf '\033[%dA\r\033[J' "${MENU_LINES:-0}"
    printf '▲  Installation cancelled\n'
    ui_outro "Done"
  fi
  exit "$code"
}

cleanup() {
  menu_restore
  spinner_abort
  if [ -n "${TMP:-}" ] && [ -d "${TMP:-}" ]; then
    rm -rf "$TMP"
  fi
}

trap cleanup EXIT
trap 'menu_interrupt 130' INT
trap 'menu_interrupt 143' TERM

# Sets SELECTED_INDEX and replaces the selector with a "Selected Option" line.
# Arrow keys move the lit dot, Enter confirms, Esc/q cancels.
select_option() {
  local question
  question="$(printf '%s' "$1" | sanitize_display)"
  shift
  local options=("$@")
  local i
  for ((i = 0; i < ${#options[@]}; i++)); do
    options[$i]="$(printf '%s' "${options[$i]}" | sanitize_display)"
  done
  local count=${#options[@]}
  local selected=0
  local saved_stty=""
  local interactive=0

  if [ "$UI_TTY" -eq 1 ] && { : </dev/tty; } 2>/dev/null; then
    if saved_stty="$(stty -g </dev/tty 2>/dev/null)"; then
      interactive=1
    fi
  fi

  if [ "$interactive" -eq 0 ]; then
    ui_sep
    printf '◆  %s\n' "$question"
    for ((i = 0; i < count; i++)); do
      printf '│  %d) %s\n' "$((i + 1))" "${options[$i]}"
    done
    printf '└  Choice [1-%d]: ' "$count"
    local answer=""
    read -r answer </dev/tty || answer=""
    printf '\n'
    case "$answer" in
      '' | *[!0-9]*)
        ui_warn "Installation cancelled"
        ui_outro "Done"
        exit 0
        ;;
    esac
    if [ "$answer" -lt 1 ] || [ "$answer" -gt "$count" ]; then
      ui_warn "Installation cancelled"
      ui_outro "Done"
      exit 0
    fi
    selected=$((answer - 1))
    printf '◇  Selected Option: %s\n' "${options[$selected]}"
    SELECTED_INDEX=$selected
    return 0
  fi

  draw_options() {
    local i marker
    printf '◆  %s\n' "$question"
    for ((i = 0; i < count; i++)); do
      if [ "$i" -eq "$selected" ]; then
        marker="●"
      else
        marker="○"
      fi
      printf '│  %s %s\n' "$marker" "${options[$i]}"
    done
    printf '└'
  }

  ui_sep
  draw_options

  MENU_STTY="$saved_stty"
  MENU_LINES=$((count + 1))
  MENU_ACTIVE=1
  MENU_CURSOR_HIDDEN=1
  stty -echo -icanon min 1 time 0 </dev/tty 2>/dev/null || true
  printf '\033[?25l'

  local key="" rest=""
  while :; do
    if ! IFS= read -rsn1 key </dev/tty; then
      continue
    fi
    if [ -z "$key" ]; then
      # `read -n 1` returns an empty value when the newline delimiter is
      # consumed, which is how Enter arrives in non-canonical mode.
      break
    fi
    case "$key" in
      $'\r' | $'\n')
        break
        ;;
      $'\033')
        if ! IFS= read -rsn2 -t 0.1 rest </dev/tty; then
          rest=""
        fi
        case "$rest" in
          '[A' | 'OA')
            selected=$(( (selected - 1 + count) % count ))
            printf '\033[%dA\r\033[J' "$MENU_LINES"
            draw_options
            ;;
          '[B' | 'OB')
            selected=$(( (selected + 1) % count ))
            printf '\033[%dA\r\033[J' "$MENU_LINES"
            draw_options
            ;;
          '')
            menu_restore
            printf '\033[%dA\r\033[J' "$MENU_LINES"
            printf '▲  Installation cancelled\n'
            ui_outro "Done"
            exit 0
            ;;
        esac
        ;;
      k | K)
        selected=$(( (selected - 1 + count) % count ))
        printf '\033[%dA\r\033[J' "$MENU_LINES"
        draw_options
        ;;
      j | J)
        selected=$(( (selected + 1) % count ))
        printf '\033[%dA\r\033[J' "$MENU_LINES"
        draw_options
        ;;
      q | Q)
        menu_restore
        printf '\033[%dA\r\033[J' "$MENU_LINES"
        printf '▲  Installation cancelled\n'
        ui_outro "Done"
        exit 0
        ;;
    esac
  done

  menu_restore
  printf '\033[%dA\r\033[J' "$MENU_LINES"
  printf '◇  Selected Option: %s\n' "${options[$selected]}"
  SELECTED_INDEX=$selected
}

ui_password() {
  local label
  label="$(printf '%s' "$1" | sanitize_display)"
  shift
  if [ "$UI_TTY" -ne 1 ]; then
    ui_sep
    printf '●  %s: ' "$label"
    if "$@"; then
      printf 'OK\n'
      return 0
    fi
    printf 'failed\n'
    return 1
  fi
  printf '│\n└  %s: ' "$label"
  if "$@"; then
    printf '\r\033[2K\033[1A\r\033[2K'
    printf '●  %s: OK\n' "$label"
    return 0
  fi
  printf '\r\033[2K\033[1A\r\033[2K'
  return 1
}

require_sudo() {
  if [ "$EXT" = ".AppImage" ] || [ "$(id -u)" -eq 0 ]; then
    SUDO=""
    return 0
  fi
  local sudo_bin=""
  if [ -x /usr/bin/sudo ]; then
    sudo_bin="/usr/bin/sudo"
  elif [ -x /bin/sudo ]; then
    sudo_bin="/bin/sudo"
  else
    sudo_bin="$(command -pv sudo 2>/dev/null || true)"
  fi
  if [ -z "$sudo_bin" ] || [ ! -x "$sudo_bin" ]; then
    die "Root privileges are required: run as root or install sudo."
  fi
  SUDO="$sudo_bin"
  if "$sudo_bin" -n true 2>/dev/null; then
    ui_step "Sudo Password: OK"
    return 0
  fi
  if ui_password "Sudo Password" "$sudo_bin" -p '' -v; then
    return 0
  fi
  die "Sudo Password: authentication failed"
}

pretty_version() {
  local version="${1#v}"
  if [[ "$version" =~ ^[0-9]{8}$ ]]; then
    printf '%s.%s.%s' "${version:0:4}" "${version:4:2}" "${version:6:2}"
  else
    printf '%s' "$version"
  fi
}

validate_version_tag() {
  local tag="$1"
  if [[ ! "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    die "Invalid version tag: use only letters, digits, '.', '_' and '-', and do not start with a punctuation character."
  fi
}

validate_asset_name() {
  local name="$1"
  if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
    die "Invalid release asset name in metadata; refusing to continue."
  fi
}

validate_download_url() {
  local url="$1"
  if [[ ! "$url" =~ ^https://[[:graph:]]+$ ]]; then
    die "Invalid download URL in release metadata; refusing to continue."
  fi
}

find_tbxa() {
  local candidate
  for candidate in /usr/bin/tbxa /bin/tbxa /usr/local/bin/tbxa; do
    if [ -f "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}

require_expected_package() {
  local pkg="$1" pkg_lc=""
  pkg_lc="$(printf '%s' "$pkg" | tr '[:upper:]' '[:lower:]')"
  if [ "$pkg_lc" != "$PKG_NAME" ]; then
    die "Refusing to uninstall unexpected package: $pkg"
  fi
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<'EOF'
install.sh - one-step installer for ToolsBoXApp (Linux).

Detects the distribution and installs the matching package from a
GitHub release:
  - Debian/Ubuntu and derivatives -> .deb via apt-get
  - Fedora/RHEL and derivatives   -> .rpm via dnf (else yum, else zypper)
  - Arch Linux and derivatives    -> .pkg.tar.zst via pacman
  - Any other distribution        -> .AppImage in ~/Applications, with an
                                     entry in the applications menu

Usage:
  curl -fsSL https://tbxm.org/install.sh | bash
  or:
  curl -fsSL https://gitlab.com/ToolsBoXCompany/get.tbxm.org/-/raw/main/install.sh | bash
  or:
  bash install.sh [VERSION]
EOF
  echo ""
  echo "Environment: TOOLBOXAPP_VERSION=<tag> pins a release (same as passing VERSION)."
  exit 0
fi
PINNED_VERSION="${TOOLBOXAPP_VERSION:-${1:-}}"
if [ -n "$PINNED_VERSION" ]; then
  validate_version_tag "$PINNED_VERSION"
  API_URL="https://api.github.com/repos/$REPO/releases/tags/$PINNED_VERSION"
else
  API_URL="https://api.github.com/repos/$REPO/releases/latest"
fi

manage_existing() {
  local current_label="Reinstall the current version"
  if [ -n "$INSTALLED_VERSION" ]; then
    ui_step "ToolsBoxApp ${INSTALLED_VERSION} is already installed"
    current_label="Reinstall the current version (${INSTALLED_VERSION})"
  else
    ui_step "ToolsBoxApp is already installed"
  fi
  select_option "What do you want to do?" \
    "Update to the latest version" \
    "$current_label" \
    "Uninstall"
  case "$SELECTED_INDEX" in
    0)
      UPDATE=1
      REINSTALL=1
      ;;
    1)
      [ -n "$INSTALLED_VERSION" ] || die "Cannot read the installed version (tbxa -v failed)."
      local y m d tag
      IFS=. read -r y m d <<<"$INSTALLED_VERSION"
      if [[ ! "$y" =~ ^[0-9]{1,8}$ ]] || [[ ! "${m:-0}" =~ ^[0-9]{1,2}$ ]] || [[ ! "${d:-0}" =~ ^[0-9]{1,2}$ ]]; then
        die "Cannot build a valid release tag from the installed version."
      fi
      tag="$(printf '%s%02d%02d' "$y" "${m:-0}" "${d:-0}")"
      validate_version_tag "$tag"
      API_URL="https://api.github.com/repos/$REPO/releases/tags/$tag"
      REINSTALL=1
      ;;
    2)
      uninstall_app
      ui_outro "Done"
      exit 0
      ;;
  esac
}

has_rpm_manager() {
  command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1 || command -v zypper >/dev/null 2>&1
}

fallback_appimage() {
  ui_warn "$*; falling back to the AppImage."
  printf '%s' ".AppImage"
}

detect_ext() {
  local id="" like=""
  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    id="$(printf '%s' "${ID:-}" | tr '[:upper:]' '[:lower:]' | sanitize_display)"
    like="$(printf '%s' "${ID_LIKE:-}" | tr '[:upper:]' '[:lower:]' | sanitize_display)"
  fi

  local family=""
  case " $like " in
    *" debian "* | *" ubuntu "*) family="debian" ;;
    *" rhel "* | *" fedora "* | *" centos "* | *" suse "* | *" opensuse "*) family="fedora" ;;
    *" arch "*) family="arch" ;;
  esac
  if [ -z "$family" ]; then
    case "$id" in
      debian | ubuntu | linuxmint | pop | elementary | zorin | kali | raspbian | pureos | parrot) family="debian" ;;
      fedora | rhel | centos | rocky | alma* | almalinux | ol | scientific | amzn | opensuse* | sles | oes) family="fedora" ;;
      arch | archarm | manjaro | endeavouros | cachyos | garuda | artix) family="arch" ;;
    esac
  fi

  case "$family" in
    debian)
      if command -v apt-get >/dev/null 2>&1; then
        printf '%s' ".deb"
      else
        fallback_appimage "apt-get not found on '$id'"
      fi
      return 0
      ;;
    fedora)
      if has_rpm_manager; then
        printf '%s' ".rpm"
      else
        fallback_appimage "no dnf/yum/zypper found on '$id'"
      fi
      return 0
      ;;
    arch)
      if command -v pacman >/dev/null 2>&1; then
        printf '%s' ".pkg.tar.zst"
      else
        fallback_appimage "pacman not found on '$id'"
      fi
      return 0
      ;;
  esac

  if command -v apt-get >/dev/null 2>&1; then
    ui_warn "/etc/os-release did not identify the distro (ID='${id:-?}'); guessing .deb via apt-get."
    printf '%s' ".deb"
  elif has_rpm_manager; then
    ui_warn "/etc/os-release did not identify the distro (ID='${id:-?}'); guessing .rpm."
    printf '%s' ".rpm"
  elif command -v pacman >/dev/null 2>&1; then
    ui_warn "/etc/os-release did not identify the distro (ID='${id:-?}'); guessing .pkg.tar.zst via pacman."
    printf '%s' ".pkg.tar.zst"
  else
    fallback_appimage "unsupported distribution (ID='${id:-?}')"
  fi
}

detect_manager() {
  case "$EXT" in
    .deb)
      printf '%s' "apt-get"
      ;;
    .rpm)
      if command -v dnf >/dev/null 2>&1; then
        printf '%s' "dnf"
      elif command -v yum >/dev/null 2>&1; then
        printf '%s' "yum"
      else
        printf '%s' "zypper"
      fi
      ;;
    .pkg.tar.zst)
      printf '%s' "pacman"
      ;;
    *)
      printf '%s' ""
      ;;
  esac
}

method_label() {
  case "$EXT" in
    .deb)
      printf '%s' "Debian package (apt-get)"
      ;;
    .rpm)
      printf 'RPM package (%s)' "$MANAGER"
      ;;
    .pkg.tar.zst)
      printf '%s' "Arch package (pacman)"
      ;;
    .AppImage)
      printf '%s' "AppImage (portable)"
      ;;
    *)
      printf '%s' "$EXT"
      ;;
  esac
}

uninstall_pkg() {
  local label="$1"
  shift
  local log
  log="$(mktemp "${TMPDIR:-/tmp}/toolsboxapp-uninstall-XXXXXX")"
  spinner_start "$label"
  if ! "$@" >"$log" 2>&1; then
    spinner_abort
    tail -n 20 "$log" >&2
    rm -f "$log"
    die "$label failed (see above)."
  fi
  rm -f "$log"
  spinner_stop
}

# Remove ToolsBoxApp through the package manager that owns it, or delete the
# files installed by this script when it was installed as an AppImage.
uninstall_app() {
  FAIL_CONTEXT="Uninstall failed"

  local tbxa_bin="" tbxa_path="" pkg="" manager=""
  tbxa_bin="${TBXA_BIN:-}"
  if [ -z "$tbxa_bin" ]; then
    tbxa_bin="$(find_tbxa 2>/dev/null || true)"
  fi
  if [ -n "$tbxa_bin" ]; then
    tbxa_path="$(readlink -f "$tbxa_bin" 2>/dev/null || true)"
    [ -n "$tbxa_path" ] || tbxa_path="$tbxa_bin"
  fi

  # Debian/Ubuntu and derivatives
  if [ -n "$tbxa_path" ] && command -v dpkg-query >/dev/null 2>&1; then
    pkg="$(dpkg-query -S "$tbxa_path" 2>/dev/null | sed -n '1s/: \/.*$//p' || true)"
    pkg="${pkg%%,*}"
    if [ -n "$pkg" ]; then
      require_expected_package "$pkg"
      EXT=".deb"
      require_sudo
      uninstall_pkg "Uninstalling $pkg with apt-get" $SUDO apt-get remove -y "$pkg"
      ui_success "ToolsBoxApp removed"
      return 0
    fi
  fi

  # Fedora/RHEL and derivatives
  if [ -n "$tbxa_path" ] && command -v rpm >/dev/null 2>&1; then
    pkg="$(rpm -qf --qf '%{NAME}\n' "$tbxa_path" 2>/dev/null | head -n 1 || true)"
    if [ -n "$pkg" ]; then
      require_expected_package "$pkg"
      if command -v dnf >/dev/null 2>&1; then
        manager="dnf"
      elif command -v yum >/dev/null 2>&1; then
        manager="yum"
      elif command -v zypper >/dev/null 2>&1; then
        manager="zypper"
      else
        die "No RPM package manager found to uninstall $pkg."
      fi
      EXT=".rpm"
      require_sudo
      if [ "$manager" = "zypper" ]; then
        uninstall_pkg "Uninstalling $pkg with zypper" $SUDO zypper --non-interactive remove "$pkg"
      else
        uninstall_pkg "Uninstalling $pkg with $manager" $SUDO "$manager" remove -y "$pkg"
      fi
      ui_success "ToolsBoxApp removed"
      return 0
    fi
  fi

  # Arch Linux and derivatives
  if [ -n "$tbxa_path" ] && command -v pacman >/dev/null 2>&1; then
    pkg="$(pacman -Qqo "$tbxa_path" 2>/dev/null | head -n 1 || true)"
    if [ -n "$pkg" ]; then
      require_expected_package "$pkg"
      EXT=".pkg.tar.zst"
      require_sudo
      uninstall_pkg "Uninstalling $pkg with pacman" $SUDO pacman -Rns --noconfirm "$pkg"
      ui_success "ToolsBoxApp removed"
      return 0
    fi
  fi

  # AppImage installed in ~/Applications by this script
  local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
  local target="$HOME/Applications/ToolsBoXApp.AppImage"
  local icon="$data_home/icons/toolsboxapp.png"
  local desktop="$data_home/applications/toolsboxapp.desktop"
  if [ -e "$target" ] || [ -e "$desktop" ]; then
    ui_step "Removing the AppImage"
    rm -f "$target" "$icon" "$desktop"
    if command -v update-desktop-database >/dev/null 2>&1; then
      update-desktop-database "$data_home/applications" >/dev/null 2>&1 || true
    fi
    ui_success "ToolsBoxApp removed"
    return 0
  fi

  die "Could not determine how ToolsBoxApp was installed; no owning package or AppImage found."
}

# --- main ---

INSTALLED_VERSION=""
HAS_TBXA=0
TBXA_BIN="$(find_tbxa 2>/dev/null || true)"
if [ -n "$TBXA_BIN" ]; then
  HAS_TBXA=1
  INSTALLED_VERSION="$("$TBXA_BIN" -v 2>/dev/null | sed -n 's/.*ToolsBoXApp[[:space:]]*\([^[:space:])]*\).*/\1/p' | sanitize_display || true)"
fi

if [ "$HAS_TBXA" -eq 1 ] && ! { : </dev/tty; } 2>/dev/null; then
  exec "$TBXA_BIN" update
fi

if [ "$HAS_TBXA" -eq 1 ]; then
  # Neutral title: the menu below can update, reinstall or uninstall.
  ui_intro "ToolsBoxApp Option"
  manage_existing
else
  ui_intro "Install"
fi

if [ -z "${REINSTALL:-}" ] && [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ] && { : </dev/tty; } 2>/dev/null; then
  ui_warn "No graphical environment detected; ToolsBoxApp is a GUI application."
  select_option "Continue anyway?" "Yes" "No"
  if [ "$SELECTED_INDEX" -ne 0 ]; then
    ui_outro "Done"
    exit 0
  fi
fi

EXT="$(detect_ext)"
MANAGER="$(detect_manager)"

ui_step "Using method: $(method_label)"
require_sudo

ARCH="$(uname -m 2>/dev/null || echo x86_64)"
case "$ARCH" in
  x86_64)          ARCH_PAT="x86_64|amd64|x86-64" ;;
  aarch64 | arm64) ARCH_PAT="aarch64|arm64" ;;
  *)               ARCH_PAT="$ARCH" ;;
esac

if command -v curl >/dev/null 2>&1; then
  fetch() { curl -fsSL --max-time 60 -H "Accept: application/vnd.github+json" -H "User-Agent: toolsboxapp-install" "$1"; }
  download() { curl -fsSL --max-time 600 -o "$2" "$1"; }
elif command -v wget >/dev/null 2>&1; then
  fetch() { wget -qO- --timeout=60 "$1"; }
  download() { wget -q --timeout=600 -O "$2" "$1"; }
else
  die "curl or wget is required to download the package."
fi

pick_asset() {
  if command -v python3 >/dev/null 2>&1; then
    EXT="$EXT" ARCH_PAT="$ARCH_PAT" python3 -c '
import json, os, re, sys
ext = os.environ["EXT"]
pat = re.compile(os.environ["ARCH_PAT"], re.IGNORECASE)
tag_re = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
name_re = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")
url_re = re.compile(r"https://[!-~]+")
doc = json.load(sys.stdin)
tag = doc.get("tag_name", "")
if not isinstance(tag, str):
    tag = ""
cands = [(a.get("name", ""), a.get("browser_download_url", ""), a.get("digest") or "")
         for a in doc.get("assets", [])
         if isinstance(a.get("name", ""), str) and a.get("name", "").endswith(ext)
         and isinstance(a.get("browser_download_url", ""), str) and a.get("browser_download_url")]
if not cands:
    print(tag)
    sys.exit(0)
arch = [(n, u, d) for n, u, d in cands if pat.search(n)]
if not arch:
    names = " ".join(n for n, _, _ in cands)
    print(f"NO_ARCH_MATCH {tag} {names}", file=sys.stderr)
    print(tag)
    sys.exit(2)
name, url, digest = arch[0]
if not tag_re.fullmatch(tag) or not name_re.fullmatch(name) or not url_re.fullmatch(url) or not isinstance(digest, str):
    print("INVALID_METADATA")
    sys.exit(0)
print(tag)
print(url)
print(name)
print(digest)
'
  elif command -v jq >/dev/null 2>&1; then
    jq -r --arg ext "$EXT" --arg pat "$ARCH_PAT" \
      '.tag_name as $tag_raw
       | ($tag_raw | if type == "string" then . else "" end) as $tag
       | [.assets[]
          | select((.name | type) == "string"
                   and (.name | endswith($ext))
                   and ((.browser_download_url | type) == "string"))
          | {name, url: .browser_download_url,
             digest: ((.digest // "") | if type == "string" then . else "" end)}]
       | if length == 0 then "\($tag)"
         else
           (map(select(.name | test($pat; "i"))) | .[0]) as $a
           | if $a == null then "NO_ARCH_MATCH"
             elif (($tag | test("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z"))
                   and ($a.name | test("\\A[A-Za-z0-9][A-Za-z0-9._+-]*\\z"))
                   and ($a.url | test("\\Ahttps://[!-~]+\\z")))
             then ($tag, $a.url, $a.name, $a.digest)
             else "INVALID_METADATA" end
         end'
  else
    die "python3 or jq is required to read the release metadata."
  fi
}

pick_checksum_asset() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, re, sys
pat = re.compile(r"(sha256|checksum)", re.IGNORECASE)
name_re = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")
url_re = re.compile(r"https://[!-~]+")
doc = json.load(sys.stdin)
assets = [(a.get("name", ""), a.get("browser_download_url", ""))
          for a in doc.get("assets", [])
          if isinstance(a.get("name", ""), str)
          and isinstance(a.get("browser_download_url", ""), str)
          and a.get("browser_download_url")]
chosen = None
for n, u in assets:
    if n == "checksums.txt":
        chosen = (n, u)
        break
if chosen is None:
    for n, u in assets:
        if pat.search(n):
            chosen = (n, u)
            break
if chosen is None:
    sys.exit(0)
n, u = chosen
if not name_re.fullmatch(n) or not url_re.fullmatch(u):
    print("INVALID_METADATA")
else:
    print(u)
    print(n)
'
  elif command -v jq >/dev/null 2>&1; then
    jq -r '[.assets[]
            | select((.browser_download_url | type) == "string"
                     and (.name | type) == "string")
            | {url: .browser_download_url, name: .name}]
           | (map(select(.name == "checksums.txt")) | .[0])
             // (map(select(.name | test("(sha256|checksum)"; "i"))) | .[0])
             // empty
           | if ((.url | test("\\Ahttps://[!-~]+\\z"))
                 and (.name | test("\\A[A-Za-z0-9][A-Za-z0-9._+-]*\\z")))
             then .url, .name
             else "INVALID_METADATA" end'
  else
    die "python3 or jq is required to read the release metadata."
  fi
}

sha256_actual() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print $1}'
  else
    return 1
  fi
}

verify_sha256_hash() {
  local file="$1" asset_name="$2" expected="$3" actual=""
  actual="$(sha256_actual "$file")" || die "Checksum found but no sha256sum/shasum tool to verify it."
  if [ "$(printf '%s' "$expected" | tr '[:upper:]' '[:lower:]')" != \
       "$(printf '%s' "$actual" | tr '[:upper:]' '[:lower:]')" ]; then
    die "SHA-256 mismatch for $asset_name (expected $expected, got $actual). Aborting."
  fi
}

verify_sha256() {
  local file="$1" asset_name="$2" sums="$3" expected=""
  expected="$(awk -v name="$asset_name" \
    '$1 ~ /^[0-9a-fA-F]{64}$/ { f=$NF; sub(/^\*/, "", f); if (f == name) { print $1; exit } }' \
    "$sums")"
  [ -n "$expected" ] || die "No SHA-256 entry for $asset_name in the checksum asset."
  verify_sha256_hash "$file" "$asset_name" "$expected"
}

spinner_start "Fetching the latest release"
if ! DOC="$(fetch "$API_URL")"; then
  die "Could not reach the GitHub API (network, rate limit, or bad tag '${PINNED_VERSION}')."
fi
spinner_stop

set +e
PICK_OUT="$(printf '%s' "$DOC" | pick_asset)"
PICK_RC="$?"
set -e
PICK_FIELDS=()
if [ -n "${PICK_OUT:-}" ]; then
  mapfile -t PICK_FIELDS <<<"$PICK_OUT"
fi
if [ "${PICK_FIELDS[0]:-}" = "INVALID_METADATA" ]; then
  die "Release metadata contains an invalid tag, URL, or asset name."
fi
if [ "$PICK_RC" -eq 2 ] || [ "${PICK_FIELDS[0]:-}" = "NO_ARCH_MATCH" ]; then
  AVAIL="$(printf '%s' "$DOC" | EXT="$EXT" python3 -c '
import json, os, sys
ext = os.environ["EXT"]
doc = json.load(sys.stdin)
print(" ".join(a.get("name", "") for a in doc.get("assets", []) if a.get("name", "").endswith(ext)))
' 2>/dev/null || printf '%s' "$DOC" | jq -r --arg ext "$EXT" '[.assets[] | select(.name | endswith($ext)) | .name] | join(" ")')"
  die "No $EXT asset matches architecture '$ARCH' (pattern: $ARCH_PAT). Available $EXT assets: ${AVAIL:-<none>}. Refusing to install a foreign-arch package."
fi
TAG="${PICK_FIELDS[0]:-}"
URL="${PICK_FIELDS[1]:-}"
ASSET_NAME="${PICK_FIELDS[2]:-}"
EXPECTED_DIGEST="${PICK_FIELDS[3]:-}"
[ -n "$URL" ] || die "No $EXT asset found in this release."
[ -n "$ASSET_NAME" ] || die "Release asset name is missing; refusing to continue."
validate_download_url "$URL"
validate_asset_name "$ASSET_NAME"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/toolsboxapp-install-XXXXXX")"
FILE="$TMP/package$EXT"

if [ -n "${UPDATE:-}" ] && [ -n "$INSTALLED_VERSION" ]; then
  ui_step "From ${INSTALLED_VERSION} → $(pretty_version "$TAG")"
elif [ -n "${UPDATE:-}" ]; then
  ui_step "Updating to version $(pretty_version "$TAG")"
elif [ -n "${REINSTALL:-}" ]; then
  ui_step "Reinstalling version $(pretty_version "$TAG")"
else
  ui_step "Installing version $(pretty_version "$TAG")"
fi

spinner_start "Downloading $ASSET_NAME"
if ! download "$URL" "$FILE"; then
  die "Download failed (network issue?)."
fi
spinner_stop

EXPECTED_SHA256=""
case "${EXPECTED_DIGEST:-}" in
  sha256:*) EXPECTED_SHA256="${EXPECTED_DIGEST#sha256:}" ;;
esac

spinner_start "Verifying SHA-256 checksum"
if [ -n "$EXPECTED_SHA256" ]; then
  verify_sha256_hash "$FILE" "$ASSET_NAME" "$EXPECTED_SHA256"
else
  CHECKSUM_INFO="$(printf '%s' "$DOC" | pick_checksum_asset || true)"
  if [ -z "$CHECKSUM_INFO" ]; then
    die "No checksums.txt asset in this release; refusing to install an unverifiable package."
  fi
  CHECKSUM_FIELDS=()
  mapfile -t CHECKSUM_FIELDS <<<"$CHECKSUM_INFO"
  if [ "${CHECKSUM_FIELDS[0]:-}" = "INVALID_METADATA" ]; then
    die "Checksum metadata contains an invalid URL or asset name."
  fi
  CHECKSUM_URL="${CHECKSUM_FIELDS[0]:-}"
  CHECKSUM_NAME="${CHECKSUM_FIELDS[1]:-}"
  [ -n "$CHECKSUM_URL" ] && [ -n "$CHECKSUM_NAME" ] || \
    die "Incomplete checksum asset metadata; refusing to continue."
  validate_download_url "$CHECKSUM_URL"
  validate_asset_name "$CHECKSUM_NAME"
  SUMS="$TMP/checksums.txt"
  if ! download "$CHECKSUM_URL" "$SUMS"; then
    die "Checksum download failed."
  fi
  verify_sha256 "$FILE" "$ASSET_NAME" "$SUMS"
fi
spinner_stop

install_appimage() {
  local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
  local app_dir="$HOME/Applications"
  local target="$app_dir/ToolsBoXApp.AppImage"
  local icon="$data_home/icons/toolsboxapp.png"
  local desktop="$data_home/applications/toolsboxapp.desktop"
  local icon_value="toolsboxapp"

  mkdir -p "$app_dir" "$data_home/icons" "$data_home/applications"
  install -m 0755 "$FILE" "$target"

  local ex="$TMP/extract" src="" c
  mkdir -p "$ex"
  if (cd "$ex" && "$target" --appimage-extract '*.png' >/dev/null 2>&1); then
    for c in "$ex/squashfs-root/toolsboxapp.png" "$ex/squashfs-root/.DirIcon"; do
      if [ -f "$c" ]; then src="$c"; break; fi
    done
    [ -n "$src" ] || src="$(find "$ex/squashfs-root" -name '*.png' 2>/dev/null | head -n 1)"
    if [ -n "$src" ] && cp -L "$src" "$icon" 2>/dev/null; then
      icon_value="$icon"
    fi
  fi
  if [ "$icon_value" = "toolsboxapp" ]; then
    ui_warn "Could not extract the icon; the menu entry will use the generic 'toolsboxapp' icon."
  fi

  cat > "$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=ToolsBoXApp
Comment=Desktop toolbox (ToolsBoXMachine content)
Exec="$target" %U
TryExec=$target
Icon=$icon_value
Terminal=false
StartupWMClass=toolsboxapp
Categories=Utility;
Keywords=ToolsBoXMachine;tbxm;tbxa;ToolsBoXApp;tb;notes;emoji;clock;tools;
EOF

  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$data_home/applications" >/dev/null 2>&1 || true
  fi
  INSTALLED_APPIMAGE="$target"
}

install_pkg() {
  local label="$1"
  shift
  if ! "$@" >"$LOG" 2>&1; then
    spinner_abort
    tail -n 20 "$LOG" >&2
    die "$label install failed (see above)."
  fi
}

if [ "$EXT" = ".AppImage" ]; then
  ui_step "Installing the AppImage"
  install_appimage
else
  spinner_start "Installing with $MANAGER"
  LOG="$TMP/pkg-manager.log"
  if [ "$EXT" = ".deb" ]; then
    install_pkg apt-get $SUDO apt-get install -y ${REINSTALL:+--reinstall} "$FILE"
  elif [ "$EXT" = ".rpm" ]; then
    if [ "$MANAGER" = "zypper" ]; then
      install_pkg zypper $SUDO "$MANAGER" --non-interactive install ${REINSTALL:+--force} --allow-unsigned-rpm "$FILE"
    elif [ -n "${REINSTALL:-}" ]; then
      install_pkg "$MANAGER" $SUDO "$MANAGER" reinstall -y "$FILE"
    else
      install_pkg "$MANAGER" $SUDO "$MANAGER" install -y "$FILE"
    fi
  else
    install_pkg pacman $SUDO pacman -U --noconfirm "$FILE"
  fi
  spinner_stop
fi

if [ -n "${UPDATE:-}" ]; then
  ui_success "Upgrade complete"
elif [ -n "${REINSTALL:-}" ]; then
  ui_success "Reinstall complete"
else
  ui_success "ToolsBoxApp installed"
fi

if [ "$EXT" = ".AppImage" ]; then
  ui_step "Installed: ${INSTALLED_APPIMAGE:-$HOME/Applications/ToolsBoxApp.AppImage}"
  ui_step "Open ToolsBoxApp from your applications menu"
  ui_step "tbxa/tbxm are only installed by the .deb/.rpm/.pkg packages"
fi

ui_outro "Done"
