#!/usr/bin/env bash
# Installs for real, with a pretend card reader plugged in BEFORE the software.
# Changes the computer it runs on, so use a throwaway one. Made for GitHub Actions.
set -euo pipefail
[ "${CI:-}" = true ] || { echo "This installs and removes software. It only runs in CI."; exit 1; }
cd "$(dirname "$0")/../.."
. lib/common.sh

title() { printf '\n=== %s\n' "$*"; }
problem() {
  echo "PROBLEM: $*"
  ls -lR /dev/bus/usb || true
  systemctl --no-pager status pcscd.service pcscd.socket || true
  sudo journalctl -u pcscd --no-pager | tail -40 || true
  sudo dmesg | tail -20 || true
  exit 1
}
node() { list_usb_readers | cut -d'|' -f2; }

title "Start clean, like a new computer"
sudo apt-get purge -y pcscd libccid opensc opensc-pkcs11 >/dev/null 2>&1 || true
if ! sudo modprobe vhci-hcd 2>/dev/null; then
  sudo apt-get update -q >/dev/null
  sudo apt-get install -y -q "linux-modules-extra-$(uname -r)" >/dev/null
  sudo modprobe vhci-hcd
fi

title "Plug in the pretend reader"
# shellcheck disable=SC2024 # the log may belong to the normal user
sudo python3 tests/integration/virtual_reader.py >/tmp/reader.log 2>&1 &
for _ in $(seq 20); do [ -z "$(node)" ] || break; sleep 0.5; done
[ -n "$(node)" ] || { cat /tmp/reader.log; problem "the pretend reader did not appear"; }
ls -l "$(node)"

title "Install"
bash install.sh </dev/null | tee /tmp/install.out || problem "install.sh failed"
grep -q 'A card is inserted and answers' /tmp/install.out || problem "the card was not found"
ls -l "$(node)"
[ ! -e "$FALLBACK_RULE" ] || problem "Ubuntu's own rules should have been enough"
[ -x /usr/bin/qdigidoc4 ] || problem "DigiDoc4 is missing"

title "Install again"
bash install.sh </dev/null >/tmp/again.out || problem "the second install failed"

if [ "$(daemon_user)" != root ]; then
  title "Break the permissions, as seen on a real Ubuntu 26.04 laptop"
  sudo chgrp root "$(node)"
  sudo udevadm trigger --settle "$(readlink -f "$(list_usb_readers | cut -d'|' -f1)")"
  [ "$(stat -c %G "$(node)")" = root ] || echo "NOTICE: a plain 'udevadm trigger' is now enough"
  result=0; bash verify.sh </dev/null || result=$?
  [ "$result" = 1 ] || problem "verify.sh did not notice"
  bash verify.sh --fix </dev/null || problem "verify.sh --fix did not repair it"
  [ "$(stat -c '%G %a' "$(node)")" = "pcscd 664" ] || problem "wrong permissions: $(ls -l "$(node)")"
else
  echo "The card service runs as root on this version, so permissions cannot break."
fi

title "Uninstall"
bash uninstall.sh --yes </dev/null || problem "uninstall.sh failed"
[ ! -e /usr/bin/qdigidoc4 ] || problem "DigiDoc4 was left behind"
[ ! -e "$RIA_LIST" ] || problem "RIA's software source was left behind"

title "All good"
