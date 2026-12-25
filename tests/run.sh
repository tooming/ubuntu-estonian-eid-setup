#!/usr/bin/env bash
# Tests with fake system commands and a fake file system. Changes nothing on
# this computer. Run: bash tests/run.sh
set -uo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
PASS=0
FAILURES=0

# --- A fake computer -----------------------------------------------------------

fake() { cat >"$T/bin/$1"; chmod +x "$T/bin/$1"; }

new_computer() { # <version> <service user>
  T=$(mktemp -d)
  export EID_ROOT="$T/root" STATE="$T/state" HOME="$T/home" XDG_STATE_HOME="$T/home/state"
  unset SSH_CONNECTION
  mkdir -p "$T/bin" "$STATE" "$HOME" "$EID_ROOT/etc/udev/rules.d" "$EID_ROOT/sys/bus/usb/devices"
  printf 'PRETTY_NAME="Ubuntu %s LTS"\nID=ubuntu\nVERSION_ID="%s"\n' "$1" "$1" >"$EID_ROOT/etc/os-release"
  echo "$2" >"$STATE/service-user"
  : >"$STATE/calls"
  : >"$STATE/packages"

  fake id <<'X'
#!/bin/bash
case "$*" in -u) echo "${FAKE_UID:-1000}" ;; "-gn "*) echo "$2" ;; esac
X
  fake sudo <<'X'
#!/bin/bash
[ "$1" != -v ] || exit "${FAKE_SUDO:-0}"
exec "$@"
X
  fake sleep <<<'#!/bin/bash'
  fake dpkg <<'X'
#!/bin/bash
echo "${FAKE_ARCH:-amd64}"
X
  fake dpkg-query <<'X'
#!/bin/bash
case "$*" in
  *Status*) grep -qx "${!#}" "$STATE/packages" && printf installed ;;
  *Version*) printf 4.11.2 ;;
esac
X
  fake apt-cache <<<'#!/bin/bash'
  fake apt-get <<'X'
#!/bin/bash
echo "apt-get $*" >>"$STATE/calls"
case " $* " in
  *" install "*) bash "$STATE/on-install" ;;
  *" purge "*) : >"$STATE/packages" ;;
esac
X
  cat >"$STATE/on-install" <<'X'
printf '%s\n' open-eid opensc libccid pcscd pcsc-tools qdigidoc4 web-eid | sort -u >"$STATE/packages"
mkdir -p "$EID_ROOT/usr/lib/pcsc/drivers/ifd-ccid.bundle" "$EID_ROOT/usr/lib/udev/rules.d"
cat >"$EID_ROOT/usr/lib/udev/rules.d/92-libccid.rules" <<'R'
ENV{ID_USB_INTERFACES}=="*:0b0000:*", GROUP="pcscd"
ATTRS{idVendor}=="0c4b", ATTRS{idProduct}=="0300", GROUP="pcscd"
R
touch "$STATE/socket-on"
X
  fake gpg <<'X'
#!/bin/bash
case "$*" in
  *--show-keys*) echo "fpr:::::::::${FAKE_FPR:-16A4D8047F6FD921EE24D3F9E9AB214DC6C83D68}:" ;;
  *--dearmor*) cat ;;
esac
X
  fake systemctl <<'X'
#!/bin/bash
echo "systemctl $*" >>"$STATE/calls"
case "$*" in
  "show -p User"*) u=$(cat "$STATE/service-user"); [ "$u" = root ] || echo "$u" ;;
  is-active*|is-enabled*) [ -e "$STATE/socket-on" ] ;;
  "enable --now"*) touch "$STATE/socket-on" ;;
  stop*) rm -f "$STATE/socket-on" ;;
esac
X
  # Like the real rules: only an "add" event changes the owner of the device.
  fake udevadm <<'X'
#!/bin/bash
echo "udevadm $*" >>"$STATE/calls"
case "$*" in
  "trigger --action=add"*)
    if [ ! -e "$STATE/rules-do-not-match" ] || [ -e "$EID_ROOT/etc/udev/rules.d/99-ubuntu-estonian-eid.rules" ]; then
      echo "root pcscd 664" >"$STATE/node"
    fi ;;
esac
X
  fake stat <<'X'
#!/bin/bash
cat "$STATE/node"
X
  fake opensc-tool <<'X'
#!/bin/bash
echo "# Detected readers (pcsc)"
[ -e "$STATE/reader" ] && [ ! -e "$STATE/pcsc-blind" ] || { echo "No smart card readers found."; exit; }
grep -q pcscd "$STATE/node" || [ "$(cat "$STATE/service-user")" = root ] || exit 1
echo "Nr.  Card  Features  Name"
if [ -e "$STATE/card" ]; then echo "0    Yes             Test Reader 00 00"; else echo "0    No              Test Reader 00 00"; fi
X
  fake timeout <<'X'
#!/bin/bash
shift; exec "$@"
X
  fake journalctl <<'X'
#!/bin/bash
cat "$STATE/journal" 2>/dev/null
X
  fake pkcs11-register <<<'#!/bin/bash'
  export PATH="$T/bin:$REAL_PATH"
}

plug_in_reader() { # <class> <vendor> <product>
  local d="$EID_ROOT/sys/bus/usb/devices/1-2"
  mkdir -p "$d/1-2:1.0" "$EID_ROOT/dev/bus/usb/001"
  echo "${1:-0b}" >"$d/1-2:1.0/bInterfaceClass"
  echo "${2:-08e6}" >"$d/idVendor"
  echo "${3:-3437}" >"$d/idProduct"
  echo 1 >"$d/busnum"
  echo 9 >"$d/devnum" # 009 in the path, which must not be read as octal
  echo "Test Reader" >"$d/product"
  touch "$EID_ROOT/dev/bus/usb/001/009" "$STATE/reader"
  echo "root root 664" >"$STATE/node"
}

run() { OUT=$(bash "$REPO/$1" "${@:2}" </dev/null 2>&1); CODE=$?; }

# --- Checks ----------------------------------------------------------------------

check() { # <description> <command...>
  local what=$1; shift
  if "$@"; then PASS=$((PASS + 1)); else
    FAILURES=$((FAILURES + 1))
    printf 'not ok: %s / %s\n--- exit %s, output:\n%s\n---\n' "$TEST" "$what" "$CODE" "$OUT"
  fi
}
code() { [ "$CODE" = "$1" ]; }
says() { grep -qF -- "$1" <<<"$OUT"; }
silent_on() { ! says "$1"; }
called() { grep -qF -- "$1" "$STATE/calls"; }
not_called() { ! called "$1"; }
exists() { [ -e "$EID_ROOT$1" ]; }
absent() { ! exists "$1"; }
REAL_PATH=$PATH

# --- Tests -----------------------------------------------------------------------

test_versions() {
  local v
  for v in 22.04:jammy 24.04:noble 26.04:resolute; do
    new_computer "${v%:*}" root
    run install.sh
    check "$v installs" code 0
    check "$v repository" grep -q "ubuntu/ ${v#*:} main" "$EID_ROOT/etc/apt/sources.list.d/ria-repository.list"
  done
  new_computer 25.10 pcscd
  run install.sh
  check "25.10 is refused" code 1
  check "25.10 says why" says "works on Ubuntu 22.04, 24.04 and 26.04"
  check "25.10 changes nothing" not_called apt-get
  new_computer 24.04 root
  sed -i.bak 's/ID=ubuntu/ID=fedora/' "$EID_ROOT/etc/os-release"
  run install.sh
  check "other distributions are refused" code 1
}

test_refusals() {
  new_computer 26.04 pcscd
  FAKE_ARCH=arm64 run install.sh
  check "arm64 is refused" says "only made for Intel and AMD"
  FAKE_UID=0 run install.sh
  check "root is refused" says "without sudo"
  FAKE_SUDO=1 run install.sh
  check "no administrator rights" says "administrator account"
  FAKE_FPR=BAD run install.sh
  check "wrong signing key" says "not the expected one"
  check "nothing was installed" not_called "install -y"
}

test_reader_plugged_in_before_install() {
  new_computer 26.04 pcscd
  plug_in_reader
  touch "$STATE/card"
  run install.sh
  check "succeeds" code 0
  check "uses an add event" called "udevadm trigger --action=add"
  check "rules are reloaded first" called "udevadm control --reload"
  check "card is found" says "A card is inserted"
  check "no custom rule" absent /etc/udev/rules.d/99-ubuntu-estonian-eid.rules
}

test_old_ubuntu_needs_no_permission_repair() {
  new_computer 24.04 root
  plug_in_reader
  touch "$STATE/card"
  run install.sh
  check "succeeds" code 0
  check "devices are left alone" not_called "udevadm trigger"
}

test_repeated_install() {
  new_computer 26.04 pcscd
  plug_in_reader
  run install.sh
  local before after
  before=$(ls -lR "$EID_ROOT/etc")
  : >"$STATE/calls"
  run install.sh
  after=$(ls -lR "$EID_ROOT/etc")
  check "second run succeeds" code 0
  check "no files rewritten" [ "$before" = "$after" ]
  check "working reader is left alone" not_called "udevadm trigger"
}

test_no_reader() {
  new_computer 26.04 pcscd
  run install.sh
  check "install still succeeds" code 0
  run verify.sh
  check "verify says exit 2" code 2
  check "says no reader" says "No card reader is plugged in"
  check "nothing is called broken" silent_on "[FAIL]"
}

test_missing_packages() {
  new_computer 26.04 pcscd
  run verify.sh
  check "fails" code 1
  check "names them" says "Some software is missing: open-eid opensc libccid pcscd pcsc-tools"
  check "names DigiDoc4" says "DigiDoc4 is not installed"
}

test_permissions() {
  new_computer 26.04 pcscd
  run install.sh
  plug_in_reader
  touch "$STATE/card"
  run verify.sh
  check "blocked reader fails" code 1
  check "explains it" says "does not let the card service use the reader"
  check "offers the repair" says "bash verify.sh --fix"
  check "changes nothing by itself" not_called "udevadm trigger"
  run verify.sh --fix
  check "repair works" code 0
  check "ends well" says "Everything works."
  run verify.sh
  check "correct permissions pass" code 0
}

test_fallback_rule() {
  new_computer 26.04 pcscd
  plug_in_reader
  touch "$STATE/card" "$STATE/rules-do-not-match"
  run install.sh
  check "succeeds" code 0
  check "rule is written" exists /etc/udev/rules.d/99-ubuntu-estonian-eid.rules
  check "rule is not world-writable" [ -z "$(grep -E 'MODE' "$EID_ROOT/etc/udev/rules.d/99-ubuntu-estonian-eid.rules")" ]
  run uninstall.sh --yes
  check "uninstall removes the rule" absent /etc/udev/rules.d/99-ubuntu-estonian-eid.rules
}

test_diagnosis() {
  new_computer 26.04 pcscd
  run install.sh
  plug_in_reader
  echo "root pcscd 664" >"$STATE/node"
  run verify.sh
  check "no card is only a note" code 2
  check "says how to insert it" says "chip going in first"
  touch "$STATE/pcsc-blind"
  run verify.sh
  check "invisible reader" says "the card service does not see it"
  echo "OpenUSBByName() Can't libusb_open(4/4): LIBUSB_ERROR_ACCESS" >"$STATE/journal"
  run verify.sh
  check "access error in the log" says "refused access to the reader"
  rm "$STATE/pcsc-blind" "$STATE/socket-on"
  run verify.sh
  check "service off" says "The card service is turned off"
  run verify.sh --fix
  check "service is turned on" silent_on "Something still needs attention"
  rm "$EID_ROOT/usr/lib/udev/rules.d/92-libccid.rules"
  run verify.sh
  check "rules missing" says "rules are missing"
  run verify.sh --fix
  check "driver is reinstalled" called "--reinstall libccid"
  rm -r "$EID_ROOT/usr/lib/pcsc/drivers/ifd-ccid.bundle"
  run verify.sh
  check "driver missing" says "driver is missing"
}

test_which_usb_devices_count() {
  new_computer 26.04 pcscd
  run install.sh
  plug_in_reader 03 046d c31c
  rm "$STATE/reader"
  run verify.sh
  check "a keyboard is not a reader" says "No card reader is plugged in"
  plug_in_reader ff 0c4b 0300
  run verify.sh
  check "an older listed reader is" says "Reader is plugged in"
}

test_uninstall() {
  new_computer 26.04 pcscd
  run install.sh
  run uninstall.sh
  check "asks first" says "Nothing was changed"
  run uninstall.sh --yes
  check "succeeds" code 0
  check "source removed" absent /etc/apt/sources.list.d/ria-repository.list
  check "key removed" absent /usr/share/keyrings/ria-repository.gpg
  run uninstall.sh --yes
  check "again is harmless" code 0
}

for TEST in $(declare -F | awk '$3 ~ /^test_/ { print $3 }'); do
  "$TEST"
  rm -rf "$T"
done
printf '%s checks passed, %s failed\n' "$PASS" "$FAILURES"
[ "$FAILURES" -eq 0 ]
