# shellcheck shell=bash
# Shared by install.sh, verify.sh and uninstall.sh. Not meant to be run directly.

# Tests point EID_ROOT at a fake file system. It is empty on a real computer.
ROOT="${EID_ROOT:-}"

RIA_FINGERPRINT="16A4D8047F6FD921EE24D3F9E9AB214DC6C83D68"
RIA_URL="https://installer.id.ee/media/ubuntu/"
# The same two paths RIA's own installer uses, so the two never conflict.
RIA_KEYRING="/usr/share/keyrings/ria-repository.gpg"
RIA_LIST="/etc/apt/sources.list.d/ria-repository.list"
FALLBACK_RULE="/etc/udev/rules.d/99-ubuntu-estonian-eid.rules"
PACKAGES=(open-eid opensc libccid pcscd pcsc-tools)

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_BOLD=$'\e[1m' C_OFF=$'\e[0m'
else
  C_RED='' C_GREEN='' C_YELLOW='' C_BOLD='' C_OFF=''
fi

step() { printf '\n%s%s%s\n' "$C_BOLD" "$*" "$C_OFF"; }
info() { printf '  %s\n' "$*"; }
ok()   { printf '  %s[ OK ]%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
warn() { printf '  %s[NOTE]%s %s\n' "$C_YELLOW" "$C_OFF" "$*"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$C_RED" "$C_OFF" "$*"; }
die()  { printf '\n%sStopped:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

as_root() {
  if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

# --- Operating system --------------------------------------------------------

# Prints one value from /etc/os-release, for example: os_value VERSION_ID
os_value() {
  local line
  line=$(grep -m1 "^$1=" "$ROOT/etc/os-release" 2>/dev/null) || return 0
  line=${line#*=}
  line=${line#\"}
  printf '%s\n' "${line%\"}"
}

# Prints RIA's repository name for this Ubuntu, or fails if it is unsupported.
supported_codename() {
  [ "$(os_value ID)" = ubuntu ] || return 1
  case "$(os_value VERSION_ID)" in
    22.04) echo jammy ;;
    24.04) echo noble ;;
    26.04) echo resolute ;;
    *) return 1 ;;
  esac
}

package_installed() {
  [ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null || true)" = installed ]
}

apt_get() {
  # A new Ubuntu often updates itself in the background. Wait for it, up to 10 minutes.
  as_root env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
    apt-get -o DPkg::Lock::Timeout=600 "$@"
}

# --- Card readers ------------------------------------------------------------

rules_file() {
  local f
  for f in /etc/udev/rules.d /usr/lib/udev/rules.d /lib/udev/rules.d; do
    if [ -s "$ROOT$f/92-libccid.rules" ]; then
      printf '%s\n' "$ROOT$f/92-libccid.rules"
      return 0
    fi
  done
  return 1
}

# A reader either says it is one (USB class 0b), or is an older model that
# Ubuntu's own rules list by its USB number.
is_reader() {
  local dev=$1 vid=$2 pid=$3 f rules
  for f in "$dev"/*:*/bInterfaceClass; do
    if [ -f "$f" ] && [ "$(cat "$f")" = 0b ]; then return 0; fi
  done
  rules=$(rules_file) || return 1
  grep -Eq "^[^#]*idVendor\}==\"$vid\".*idProduct\}==\"$pid\".*GROUP=\"pcscd\"" "$rules"
}

# Prints one line per connected reader: <sysfs path>|<device node>|<name>
list_usb_readers() {
  local dev vid pid name node
  for dev in "$ROOT"/sys/bus/usb/devices/*; do
    [ -f "$dev/idVendor" ] || continue
    vid=$(cat "$dev/idVendor")
    pid=$(cat "$dev/idProduct")
    is_reader "$dev" "$vid" "$pid" || continue
    name=$(cat "$dev/product" 2>/dev/null || true)
    node=$(printf '%s/dev/bus/usb/%03d/%03d' "$ROOT" \
      "$((10#$(cat "$dev/busnum")))" "$((10#$(cat "$dev/devnum")))")
    printf '%s|%s|%s\n' "$dev" "$node" "${name:-Card reader} ($vid:$pid)"
  done
}

# Ubuntu 26.04 runs the card service as the user "pcscd". Older versions run it
# as root, where USB permissions cannot get in the way.
daemon_user() {
  local user
  user=$(systemctl show -p User --value pcscd.service 2>/dev/null || true)
  printf '%s\n' "${user:-root}"
}

node_accessible() {
  local user group owner node_group mode
  user=$(daemon_user)
  [ -e "$1" ] || return 1
  [ "$user" != root ] || return 0
  group=$(id -gn "$user" 2>/dev/null) || return 1
  read -r owner node_group mode <<<"$(stat -c '%U %G %a' "$1")"
  mode=$((8#$mode))
  if [ "$owner" = "$user" ]; then (( (mode & 0600) == 0600 )); return; fi
  if [ "$node_group" = "$group" ]; then (( (mode & 0060) == 0060 )); return; fi
  (( (mode & 0006) == 0006 ))
}

# Prints the readers the card service is not allowed to open.
list_blocked_readers() {
  local dev node name
  while IFS='|' read -r dev node name; do
    if [ -n "$dev" ] && ! node_accessible "$node"; then
      printf '%s|%s|%s\n' "$dev" "$node" "$name"
    fi
  done <<<"$(list_usb_readers)"
}

# Prints one line per reader the card service can use: <Yes|No>|<name>
# Yes means a card is inserted.
list_pcsc_readers() {
  local out
  out=$(LC_ALL=C timeout 15 opensc-tool --list-readers 2>/dev/null || true)
  if ! grep -Eq '^[0-9]+ ' <<<"$out" && [ "${1:-}" = as-root ]; then
    out=$(as_root env LC_ALL=C timeout 15 opensc-tool --list-readers 2>/dev/null || true)
  fi
  sed -nE 's/^[0-9]+ +(Yes|No) +/\1|/p' <<<"$out"
}

# --- Repairs -----------------------------------------------------------------

restart_card_service() {
  as_root systemctl unmask pcscd.socket pcscd.service >/dev/null 2>&1 || true
  as_root systemctl daemon-reload
  # The socket cannot be started while the service runs, so stop the service
  # first. The socket starts it again as soon as a program needs it.
  as_root systemctl stop pcscd.service pcscd.socket
  as_root systemctl reset-failed pcscd.service pcscd.socket >/dev/null 2>&1 || true
  as_root systemctl enable --now pcscd.socket
}

# Runs Ubuntu's rules again for readers that are already plugged in.
#
# --action=add matters. Ubuntu's 92-libccid.rules skips every other action, and
# udevadm trigger sends "change" unless told otherwise. Only the blocked readers
# are touched, not the other USB devices.
reapply_rules() {
  local dev node name
  while IFS='|' read -r dev node name; do
    [ -n "$dev" ] || continue
    info "Giving the card service access to: $name"
    as_root udevadm trigger --action=add --settle "$(readlink -f "$dev")"
  done <<<"$(list_blocked_readers)"
}

write_fallback_rule() {
  local group
  group=$(id -gn "$(daemon_user)")
  info "Ubuntu's own rules do not cover this reader. Adding $FALLBACK_RULE"
  as_root tee "$ROOT$FALLBACK_RULE" >/dev/null <<RULE
# Added by ubuntu-estonian-eid-setup, because Ubuntu's 92-libccid.rules did not
# give the card service access to a connected reader. Safe to delete.
ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{ID_USB_INTERFACES}=="*:0b????:*", GROUP="$group"
RULE
}

# Fails if a connected reader is still blocked afterwards.
repair_readers() {
  if ! rules_file >/dev/null; then
    info "The card reader rules are missing. Reinstalling them."
    apt_get install -y --reinstall libccid
  fi
  # Needed even when the rules did not change: a rule naming a group that did
  # not exist yet when it was loaded is ignored until the next reload.
  as_root udevadm control --reload
  reapply_rules
  if [ -n "$(list_blocked_readers)" ]; then
    write_fallback_rule
    as_root udevadm control --reload
    reapply_rules
  fi
  restart_card_service
  [ -z "$(list_blocked_readers)" ]
}
