#!/usr/bin/env bash
#
# setup-t2-mac-wifi.sh
#
# Sets up WiFi on T2-generation Intel Macs (Mac mini 2018 "Macmini8,1" and its
# siblings) whose wireless is a Broadcom BCM4364/BCM4377 driven by the in-kernel
# `brcmfmac` driver. Unlike the 2011-2014 Mac minis (BCM4331/BCM4360, handled by
# setup-broadcom-wifi.sh via the proprietary `wl` driver), these chips need
# Apple-specific firmware + NVRAM that is NOT redistributable and must be
# extracted from macOS. This script automates detection, firmware acquisition
# (via the official t2linux firmware tool), driver reload, and connection.
#
# Lineup coverage:
#   2011/2012/2014 Mac mini (BCM4331/BCM4360) -> use ./setup-broadcom-wifi.sh
#   2018 Mac mini  (BCM4364, T2)              -> THIS script
#
# Tested on: Debian/Ubuntu (apt). Firmware extraction is delegated to the
# upstream, maintained t2linux tool rather than reimplemented here.
#
# IMPORTANT: T2 Macs generally need a T2-patched kernel (apple-bce et al.) for
# the hardware to enumerate at all. This script DETECTS that and warns; it does
# not install a custom kernel for you (too invasive to do silently). See
# https://wiki.t2linux.org if the wifi PCI device never appears.
#
# Usage:
#   sudo ./setup-t2-mac-wifi.sh                      # detect + use local firmware sources (EFI/macOS)
#   sudo ./setup-t2-mac-wifi.sh --download-firmware  # also allow downloading macOS recovery (~2GB+)
#   sudo ./setup-t2-mac-wifi.sh --method get_from_efi    # force a specific firmware source
#   sudo ./setup-t2-mac-wifi.sh --ssid NAME [--password PASS]
#   sudo ./setup-t2-mac-wifi.sh --dry-run            # show what would happen, change nothing
#
set -Eeuo pipefail

# ----------------------------------------------------------------------------
# Config / args
# ----------------------------------------------------------------------------
SSID=""
PASSWORD=""
DRY_RUN=0
DOWNLOAD_FW=0
METHOD=""                      # get_from_efi | get_from_macos | get_from_online (auto if empty)
FW_TOOL_URL="https://wiki.t2linux.org/tools/firmware.sh"
FW_DIR="/lib/firmware/brcm"
TMPDIR_WORK=""

# PCI device IDs (vendor 14e4 = Broadcom) used by T2-Mac WiFi.
T2_WIFI_IDS=(
  "14e4:4364"  # BCM4364
  "14e4:4464"  # BCM4364 (alt rev)
  "14e4:4488"  # BCM4377 (some T2 Macs)
  "14e4:4425"  # BCM4378 (later T2/Apple)
)
# IDs that belong to the OLDER wl-based path (so we can redirect the user).
WL_WIFI_IDS=("14e4:43a0" "14e4:4331" "14e4:4353" "14e4:4357" "14e4:43b1" "14e4:4365")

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

run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "    ${C_YEL}would run:${C_RST} $*"
  else
    "$@"
  fi
}

cleanup() { [[ -n "$TMPDIR_WORK" && -d "$TMPDIR_WORK" ]] && rm -rf "$TMPDIR_WORK" || true; }
# EXIT only cleans up (no message — die() already prints clean errors).
# ERR catches *unexpected* failures and reports the failing line.
trap cleanup EXIT
trap 'die "Unexpected failure at line $LINENO (exit $?)."' ERR

# ----------------------------------------------------------------------------
# Argument parsing
# ----------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ssid)               SSID="${2:-}"; shift 2 ;;
    --password)           PASSWORD="${2:-}"; shift 2 ;;
    --method)             METHOD="${2:-}"; shift 2 ;;
    --download-firmware)  DOWNLOAD_FW=1; shift ;;
    --dry-run)            DRY_RUN=1; shift ;;
    -h|--help)
      grep '^#' "$0" | sed 's/^# \{0,1\}//' | sed -n '2,45p'
      exit 0 ;;
    *) die "Unknown argument: $1 (use --help)" ;;
  esac
done

# ----------------------------------------------------------------------------
# Detection
# ----------------------------------------------------------------------------
MODEL=""
WIFI_ID=""
detect_hardware() {
  info "Detecting hardware..."
  command -v lspci >/dev/null 2>&1 || die "lspci not found. Install: sudo apt-get install -y pciutils"

  MODEL="$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown)"
  info "Model (DMI product_name): ${MODEL}"
  case "$MODEL" in
    Macmini*|MacBook*|iMac*|MacPro*) : ;;  # Apple hardware, continue
    *) warn "DMI does not report Apple hardware ('${MODEL}'). Continuing on PCI-ID match only." ;;
  esac

  # Is this an older wl-based card? If so, redirect to the other script.
  for id in "${WL_WIFI_IDS[@]}"; do
    if lspci -nn -d "$id" 2>/dev/null | grep -q .; then
      warn "This machine has a Broadcom ${id} card (the older 'wl'/broadcom-sta path)."
      die  "Use the companion script instead:  sudo ./setup-broadcom-wifi.sh"
    fi
  done

  # Find a T2-era wifi device.
  for id in "${T2_WIFI_IDS[@]}"; do
    if lspci -nn -d "$id" 2>/dev/null | grep -q .; then
      WIFI_ID="$id"
      ok "Found T2-era Broadcom WiFi [$id]: $(lspci -nn -d "$id" | sed 's/^[0-9a-f:.]* //')"
      break
    fi
  done

  if [[ -z "$WIFI_ID" ]]; then
    warn "No known T2 WiFi PCI device found. Detected Broadcom devices:"
    lspci -nn -d 14e4: >&2 || true
    if [[ "$MODEL" == Macmini8,1 || "$MODEL" == Mac* ]]; then
      warn "This looks like a T2 Mac but the WiFi PCIe device isn't enumerated."
      die  "That almost always means the running kernel lacks T2 support (apple-bce). Install a t2linux kernel first: https://wiki.t2linux.org"
    fi
    die "No supported T2 WiFi card detected. If this is a 2011-2014 Mac mini, use ./setup-broadcom-wifi.sh."
  fi
}

# ----------------------------------------------------------------------------
# Preflight
# ----------------------------------------------------------------------------
preflight() {
  info "Running preflight checks..."
  [[ $DRY_RUN -eq 1 || $EUID -eq 0 ]] || die "Must run as root. Try: sudo $0 $*"
  command -v apt-get >/dev/null 2>&1 || die "This script targets Debian/Ubuntu (apt-get not found)."

  # brcmfmac is in-kernel; confirm it exists for this kernel.
  if ! modinfo brcmfmac >/dev/null 2>&1; then
    die "brcmfmac driver not found for kernel $(uname -r). Your kernel is unusual; a t2linux kernel is recommended."
  fi
  ok "brcmfmac driver present."

  # T2 kernel sanity check: warn (don't fail) if apple-bce isn't available.
  if ! modinfo apple-bce >/dev/null 2>&1 && [[ ! -d /proc/device-tree ]]; then
    warn "apple-bce module not found — you may be on a stock kernel without T2 patches."
    warn "If wifi/audio/keyboard misbehave, install the t2linux kernel: https://wiki.t2linux.org"
  fi

  run env DEBIAN_FRONTEND=noninteractive apt-get install -y network-manager curl >/dev/null 2>&1 || \
    run apt-get install -y network-manager curl || warn "Could not pre-install network-manager/curl; will continue."
}

# ----------------------------------------------------------------------------
# Firmware: is it already there?
# ----------------------------------------------------------------------------
firmware_present() {
  # Success signal: at least one brcmfmac BCM4364/4377/4378 firmware blob exists.
  ls "$FW_DIR"/brcmfmac4364*-pcie.bin \
     "$FW_DIR"/brcmfmac4377*-pcie.bin \
     "$FW_DIR"/brcmfmac4378*-pcie.bin 2>/dev/null | grep -q .
}

# ----------------------------------------------------------------------------
# Firmware acquisition via the official t2linux tool
# ----------------------------------------------------------------------------
acquire_firmware() {
  if firmware_present; then
    ok "BCM firmware already installed in ${FW_DIR}; skipping extraction."
    return
  fi
  info "Apple WiFi firmware not present in ${FW_DIR}; acquiring it."

  if [[ $DRY_RUN -eq 1 ]]; then
    echo "    ${C_YEL}would:${C_RST} download ${FW_TOOL_URL}, then run it with method '${METHOD:-auto}'"
    return
  fi

  TMPDIR_WORK="$(mktemp -d)"
  local tool="${TMPDIR_WORK}/firmware.sh"

  info "Downloading official t2linux firmware tool from: ${FW_TOOL_URL}"
  curl -fsSL "$FW_TOOL_URL" -o "$tool" || die "Failed to download firmware tool from ${FW_TOOL_URL}"
  # Basic sanity + provenance: it must look like a shell script, and we record its hash.
  head -1 "$tool" | grep -qE '^#!.*sh' || die "Downloaded firmware tool does not look like a shell script — aborting for safety."
  ok "Firmware tool downloaded ($(wc -l < "$tool") lines, sha256 $(sha256sum "$tool" | cut -c1-16)...)."
  warn "This tool is maintained by the t2linux project, not by this script. Review it if you want: ${tool}"

  # Decide method order. Local sources first (fast, no download); online last and opt-in.
  local methods=()
  if [[ -n "$METHOD" ]]; then
    methods=("$METHOD")
  else
    methods=(get_from_efi get_from_macos)
    [[ $DOWNLOAD_FW -eq 1 ]] && methods+=(get_from_online)
  fi

  local success=0
  for m in "${methods[@]}"; do
    info "Attempting firmware acquisition: ${m}"
    if [[ "$m" == "get_from_online" ]]; then
      warn "Downloading a macOS recovery image from Apple (~2GB+, may take a while)..."
    fi
    # -i = non-interactive. Tool auto-installs its own deps (dmg2img etc.).
    if bash "$tool" -i "$m" 2>&1 | sed 's/^/    /'; then
      if firmware_present; then success=1; ok "Firmware installed via '${m}'."; break; fi
      warn "'${m}' ran but no firmware landed in ${FW_DIR}; trying next method."
    else
      warn "Method '${m}' failed; trying next."
    fi
  done

  if [[ $success -ne 1 ]]; then
    if [[ $DOWNLOAD_FW -ne 1 && -z "$METHOD" ]]; then
      die "No local firmware source worked. If you have no macOS partition/EFI copy, re-run with --download-firmware to fetch it from Apple."
    fi
    die "Firmware acquisition failed. See https://wiki.t2linux.org/guides/wifi-bluetooth/ for manual steps."
  fi
}

# ----------------------------------------------------------------------------
# Reload driver + bring up interface
# ----------------------------------------------------------------------------
WIFI_IFACE=""
reload_and_up() {
  info "Reloading brcmfmac and starting NetworkManager..."
  run modprobe -r brcmfmac 2>/dev/null || true
  run modprobe brcmfmac
  run systemctl enable --now NetworkManager

  [[ $DRY_RUN -eq 1 ]] && { WIFI_IFACE="wlpXsY"; return; }

  sleep 2
  if ! dmesg 2>/dev/null | grep -i brcmfmac | tail -5 | grep -qiv 'fail\|error'; then
    dmesg 2>/dev/null | grep -i brcmfmac | tail -5 | sed 's/^/    /' || true
  fi

  for _ in $(seq 1 12); do
    WIFI_IFACE="$(nmcli -t -f DEVICE,TYPE device status 2>/dev/null | awk -F: '$2=="wifi"{print $1; exit}')"
    [[ -n "$WIFI_IFACE" ]] && break
    sleep 1
  done
  [[ -n "$WIFI_IFACE" ]] || die "No wifi interface appeared. Check: sudo journalctl -k --grep=brcmfmac"
  ok "Wireless interface: ${WIFI_IFACE}"

  rfkill unblock wifi 2>/dev/null || true
  run nmcli radio wifi on || true
}

# ----------------------------------------------------------------------------
# Connect (optional) — same UX as setup-broadcom-wifi.sh
# ----------------------------------------------------------------------------
connect_wifi() {
  [[ -n "$SSID" ]] || { info "No --ssid given; connect later with: nmcli device wifi connect \"SSID\" password \"PASS\""; return; }
  info "Scanning for networks..."
  run nmcli device wifi rescan || true
  [[ $DRY_RUN -eq 0 ]] && sleep 4
  if [[ -z "$PASSWORD" && $DRY_RUN -eq 0 ]]; then
    read -rs -p "Password for '${SSID}': " PASSWORD; echo
  fi
  info "Connecting to '${SSID}'..."
  if [[ -n "$PASSWORD" ]]; then
    run nmcli device wifi connect "$SSID" password "$PASSWORD" || die "Connection to '${SSID}' failed."
  else
    run nmcli device wifi connect "$SSID" || die "Connection to '${SSID}' failed."
  fi
  ok "Connected to '${SSID}' (autoconnect enabled by default)."
}

# ----------------------------------------------------------------------------
# Verify
# ----------------------------------------------------------------------------
verify() {
  [[ $DRY_RUN -eq 1 ]] && { info "Dry run complete — no changes were made."; return; }
  info "Verifying..."
  echo "  firmware:  $(ls "$FW_DIR"/brcmfmac43*-pcie.bin 2>/dev/null | xargs -n1 basename 2>/dev/null | tr '\n' ' ')"
  echo "  interface: ${WIFI_IFACE} -> $(ip -brief addr show "$WIFI_IFACE" 2>/dev/null | awk '{$1="";print}' | xargs)"
  if [[ -n "$SSID" ]]; then
    if ping -c2 -W3 -I "$WIFI_IFACE" 1.1.1.1 >/dev/null 2>&1; then
      ok "Internet reachable over ${WIFI_IFACE}. All done."
    else
      warn "Connected but ping over wifi failed; if ethernet is plugged in this can be normal (routing)."
    fi
  else
    ok "Driver + firmware ready. Connect with: nmcli device wifi connect \"SSID\" password \"PASS\""
  fi
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
main() {
  [[ $DRY_RUN -eq 1 ]] && warn "DRY RUN: showing actions only, making no changes."
  detect_hardware
  preflight "$@"
  acquire_firmware
  reload_and_up
  connect_wifi
  verify
}
main "$@"
