#!/usr/bin/env bash
#
# setup-broadcom-wifi.sh
#
# Sets up Broadcom BCM43xx wireless cards (e.g. BCM4360 14e4:43a0, common in
# Apple hardware) that require the proprietary `wl` driver from
# broadcom-sta-dkms instead of the open-source b43/bcma/brcmsmac drivers.
#
# Tested on: Ubuntu 26.04 LTS, kernel 7.0.x, BCM4360.
# Requires:  Debian/Ubuntu (apt), a working internet connection (e.g. ethernet)
#            to download packages, and root (run with sudo).
#
# Usage:
#   sudo ./setup-broadcom-wifi.sh                 # install driver, bring up interface
#   sudo ./setup-broadcom-wifi.sh --ssid NAME     # also connect (prompts for password)
#   sudo ./setup-broadcom-wifi.sh --ssid NAME --password PASS
#   sudo ./setup-broadcom-wifi.sh --dry-run       # show what would happen, change nothing
#
set -Eeuo pipefail

# ----------------------------------------------------------------------------
# Config / args
# ----------------------------------------------------------------------------
SSID=""
PASSWORD=""
DRY_RUN=0

# Broadcom chips that need the proprietary wl driver. PCI IDs (vendor:device).
# Add more here if you encounter other models.
WL_PCI_IDS=(
  "14e4:43a0"  # BCM4360
  "14e4:4331"  # BCM4331
  "14e4:4353"  # BCM43224
  "14e4:4357"  # BCM43225
  "14e4:4727"  # BCM4313
  "14e4:43b1"  # BCM4352
  "14e4:4365"  # BCM43142
)

# Open-source modules that conflict with wl and must be unloaded/blacklisted.
CONFLICTING_MODULES=(b43 b43legacy bcma brcm80211 brcmsmac brcmfmac ssb)

# ----------------------------------------------------------------------------
# Output helpers
# ----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_BLU=$'\033[34m'; C_RST=$'\033[0m'
else
  C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_RST=""
fi
info()  { echo "${C_BLU}[*]${C_RST} $*"; }
ok()    { echo "${C_GRN}[+]${C_RST} $*"; }
warn()  { echo "${C_YEL}[!]${C_RST} $*" >&2; }
die()   { echo "${C_RED}[x]${C_RST} $*" >&2; exit 1; }

# Run a command, or just print it in dry-run mode.
run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "    ${C_YEL}would run:${C_RST} $*"
  else
    "$@"
  fi
}

# Error trap: report which line failed.
trap 'die "Failed at line $LINENO (exit $?). No further changes made."' ERR

# ----------------------------------------------------------------------------
# Argument parsing
# ----------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ssid)      SSID="${2:-}"; shift 2 ;;
    --password)  PASSWORD="${2:-}"; shift 2 ;;
    --dry-run)   DRY_RUN=1; shift ;;
    -h|--help)
      grep '^#' "$0" | sed 's/^# \{0,1\}//' | sed -n '2,40p'
      exit 0 ;;
    *) die "Unknown argument: $1 (use --help)" ;;
  esac
done

# ----------------------------------------------------------------------------
# Preflight checks
# ----------------------------------------------------------------------------
preflight() {
  info "Running preflight checks..."

  [[ $DRY_RUN -eq 1 || $EUID -eq 0 ]] || die "Must run as root. Try: sudo $0 $*"

  command -v apt-get >/dev/null 2>&1 \
    || die "This script targets Debian/Ubuntu (apt-get not found)."

  command -v lspci >/dev/null 2>&1 \
    || die "lspci not found. Install it: sudo apt-get install -y pciutils"

  # Detect a supported Broadcom card.
  local found=""
  for id in "${WL_PCI_IDS[@]}"; do
    if lspci -nn -d "$id" 2>/dev/null | grep -q .; then
      found="$id"
      ok "Found supported Broadcom card [$id]: $(lspci -nn -d "$id" | sed 's/^[0-9a-f:.]* //')"
      break
    fi
  done
  if [[ -z "$found" ]]; then
    warn "No known wl-requiring Broadcom card detected via PCI IDs."
    warn "Detected network controllers:"
    lspci -nn | grep -iE 'network|wireless|ethernet' >&2 || true
    die  "Aborting. If your card is Broadcom but not listed, add its ID to WL_PCI_IDS."
  fi

  # Kernel headers are needed for the DKMS build.
  local kver; kver="$(uname -r)"
  if ! dpkg -l "linux-headers-${kver}" 2>/dev/null | grep -q '^ii'; then
    warn "Kernel headers for ${kver} not installed; will attempt to install them."
  fi

  # Internet check (driver download). Don't hard-fail in case of odd DNS setups.
  if ! ping -c1 -W3 archive.ubuntu.com >/dev/null 2>&1; then
    warn "Could not reach archive.ubuntu.com. apt may fail if you have no internet."
    warn "Plug in ethernet before running this script."
  else
    ok "Internet connectivity OK."
  fi
}

# ----------------------------------------------------------------------------
# Step 1: Install packages
# ----------------------------------------------------------------------------
install_packages() {
  info "Installing dkms, broadcom-sta-dkms, network-manager, headers..."
  local kver; kver="$(uname -r)"

  run apt-get update -qq
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y \
      dkms \
      broadcom-sta-dkms \
      network-manager \
      "linux-headers-${kver}"

  # Verify the DKMS module actually built and is installed for this kernel.
  if [[ $DRY_RUN -eq 0 ]]; then
    if ! modinfo wl >/dev/null 2>&1; then
      warn "DKMS status:"; dkms status 2>/dev/null || true
      die "The 'wl' module did not build/install. The broadcom-sta source may be incompatible with kernel ${kver}. Check: sudo dkms status"
    fi
    ok "wl module built and installed: $(modinfo -n wl)"
  fi
}

# ----------------------------------------------------------------------------
# Step 2: Swap kernel modules live (avoid a reboot)
# ----------------------------------------------------------------------------
swap_modules() {
  info "Unloading conflicting open-source modules and loading wl..."

  # broadcom-sta-dkms installs /etc/modprobe.d/broadcom-sta-dkms.conf that
  # blacklists the conflicting modules for future boots. Make sure it exists.
  if [[ $DRY_RUN -eq 0 && ! -f /etc/modprobe.d/broadcom-sta-dkms.conf ]]; then
    warn "Expected blacklist file missing; creating it."
    {
      echo "# Added by setup-broadcom-wifi.sh: wl conflicts with these"
      for m in "${CONFLICTING_MODULES[@]}"; do echo "blacklist $m"; done
    } > /etc/modprobe.d/broadcom-sta-dkms.conf
    run update-initramfs -u
  fi

  # Unload conflicting modules (ignore "not loaded" errors).
  for m in "${CONFLICTING_MODULES[@]}"; do
    if lsmod | grep -q "^${m} "; then
      run modprobe -r "$m" || warn "Could not unload $m (in use?); a reboot will apply the blacklist."
    fi
  done
  # cordic is pulled in by b43; harmless if absent.
  lsmod | grep -q '^cordic ' && run modprobe -r cordic 2>/dev/null || true

  run modprobe wl

  if [[ $DRY_RUN -eq 0 ]]; then
    sleep 2
    lsmod | grep -q '^wl ' || die "wl module failed to load. Try rebooting, then re-run."
    ok "wl module loaded."
  fi
}

# ----------------------------------------------------------------------------
# Step 3: Find the wireless interface and enable NetworkManager
# ----------------------------------------------------------------------------
WIFI_IFACE=""
bring_up_interface() {
  info "Enabling NetworkManager and locating the wireless interface..."
  run systemctl enable --now NetworkManager

  [[ $DRY_RUN -eq 1 ]] && { WIFI_IFACE="wlpXsY"; return; }

  # Give the interface a few seconds to appear after the driver loads.
  for _ in $(seq 1 10); do
    WIFI_IFACE="$(nmcli -t -f DEVICE,TYPE device status 2>/dev/null \
                  | awk -F: '$2=="wifi"{print $1; exit}')"
    [[ -n "$WIFI_IFACE" ]] && break
    sleep 1
  done
  [[ -n "$WIFI_IFACE" ]] || die "No wifi interface found. Check 'dmesg | grep wl' and 'rfkill list'."
  ok "Wireless interface: ${WIFI_IFACE}"

  # Make sure the radio isn't soft/hard blocked.
  if rfkill list 2>/dev/null | grep -A2 -i 'wireless lan' | grep -qi 'blocked: yes'; then
    warn "Wireless is rfkill-blocked; attempting to unblock."
    run rfkill unblock wifi || true
  fi
  run nmcli radio wifi on || true
}

# ----------------------------------------------------------------------------
# Step 4: Connect to a network (optional)
# ----------------------------------------------------------------------------
connect_wifi() {
  [[ -n "$SSID" ]] || { info "No --ssid given; skipping connection. Connect later with: nmcli device wifi connect \"SSID\" password \"PASS\""; return; }

  info "Scanning for networks..."
  run nmcli device wifi rescan || true
  [[ $DRY_RUN -eq 0 ]] && sleep 4

  if [[ -z "$PASSWORD" && $DRY_RUN -eq 0 ]]; then
    read -rs -p "Password for '${SSID}': " PASSWORD; echo
  fi

  info "Connecting to '${SSID}'..."
  if [[ -n "$PASSWORD" ]]; then
    run nmcli device wifi connect "$SSID" password "$PASSWORD" \
      || die "Connection to '${SSID}' failed (wrong password, or SSID out of range?)."
  else
    run nmcli device wifi connect "$SSID" \
      || die "Connection to '${SSID}' failed."
  fi
  [[ $DRY_RUN -eq 0 ]] && nmcli -f connection.autoconnect connection show "$SSID" >/dev/null 2>&1 || true
  ok "Connected to '${SSID}' (autoconnect enabled by default)."
}

# ----------------------------------------------------------------------------
# Step 5: Verify
# ----------------------------------------------------------------------------
verify() {
  [[ $DRY_RUN -eq 1 ]] && { info "Dry run complete — no changes were made."; return; }
  info "Verifying..."
  echo "  driver:    $(lspci -nnk | grep -A2 -iE 'network controller' | grep -i 'driver in use' | sed 's/^[[:space:]]*//' || echo '?')"
  echo "  interface: ${WIFI_IFACE} -> $(ip -brief addr show "$WIFI_IFACE" 2>/dev/null | awk '{$1="";print}' | xargs)"
  if [[ -n "$SSID" ]]; then
    if ping -c2 -W3 -I "$WIFI_IFACE" 1.1.1.1 >/dev/null 2>&1; then
      ok "Internet reachable over ${WIFI_IFACE}. All done."
    else
      warn "Connected but ping over wifi failed. If ethernet is plugged in this can be normal (routing); test by unplugging ethernet."
    fi
  else
    ok "Driver and interface are ready. Connect with: nmcli device wifi connect \"SSID\" password \"PASS\""
  fi
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
main() {
  [[ $DRY_RUN -eq 1 ]] && warn "DRY RUN: showing actions only, making no changes."
  preflight "$@"
  install_packages
  swap_modules
  bring_up_interface
  connect_wifi
  verify
}
main "$@"
