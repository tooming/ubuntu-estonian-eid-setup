#!/usr/bin/env bash
# Checks the Estonian ID-card setup and can repair the card reader.
# Exit code: 0 all good, 1 something is broken, 2 works but no reader or card.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"

FAILED=0
NOTED=0
REPAIRABLE=0
AFTER_INSTALL=0

fail() { bad "$1"; shift; local l; for l in "$@"; do info "       $l"; done; FAILED=1; }
note() { warn "$1"; shift; local l; for l in "$@"; do info "       $l"; done; NOTED=1; }

check_os() {
  if supported_codename >/dev/null; then
    ok "Ubuntu version: $(os_value PRETTY_NAME)"
  else
    fail "Ubuntu version: $(os_value PRETTY_NAME) is not supported" "Use Ubuntu 22.04, 24.04 or 26.04."
  fi
}

check_packages() {
  local p missing=()
  for p in "${PACKAGES[@]}"; do package_installed "$p" || missing+=("$p"); done
  if [ "${#missing[@]}" -eq 0 ]; then
    ok "ID-card software is installed"
  else
    fail "Some software is missing: ${missing[*]}" "Run: bash install.sh"
  fi
}

check_digidoc() {
  if package_installed qdigidoc4; then
    ok "DigiDoc4 $(dpkg-query -W -f='${Version}' qdigidoc4)"
  else
    fail "DigiDoc4 is not installed" "Run: bash install.sh"
  fi
}

check_service() {
  if ! package_installed pcscd; then
    fail "The card service is not installed" "Run: bash install.sh"
  elif systemctl is-active --quiet pcscd.socket && systemctl is-enabled --quiet pcscd.socket; then
    ok "Card service is ready"
  else
    # The service itself is normally stopped until a program needs it.
    fail "The card service is turned off"
    REPAIRABLE=1
  fi
}

check_driver() {
  if [ ! -d "$ROOT/usr/lib/pcsc/drivers/ifd-ccid.bundle" ]; then
    fail "The card reader driver is missing" "Run: bash install.sh"
  elif ! rules_file >/dev/null; then
    fail "The card reader rules are missing"
    REPAIRABLE=1
  else
    ok "Card reader driver is installed"
  fi
}

# Says why a reader that is plugged in does not work.
explain_reader_problem() {
  local log
  log=$(journalctl -u pcscd.service --since '-10 min' --no-pager -q 2>/dev/null || true)
  if grep -q LIBUSB_ERROR_ACCESS <<<"$log"; then
    fail "The card service was refused access to the reader"
  elif grep -q LIBUSB_ERROR_BUSY <<<"$log"; then
    fail "Another program is using the reader" "Close other ID-card or security-key programs."
  else
    fail "The reader is plugged in, but the card service does not see it" \
      "If a repair does not help, try another USB port." \
      "Very old or unusual readers may not be supported:" \
      "https://ccid.apdu.fr/ccid/section.html"
  fi
  REPAIRABLE=1
}

check_reader() {
  local usb blocked pcsc='' mode='' name i tries=1
  usb=$(list_usb_readers)
  if [ -n "$usb" ]; then
    while IFS='|' read -r _ _ name; do ok "Reader is plugged in: $name"; done <<<"$usb"
    blocked=$(list_blocked_readers)
    if [ -n "$blocked" ]; then
      fail "Ubuntu does not let the card service use the reader" \
        "This happens when the reader was plugged in before the software was installed."
      REPAIRABLE=1
      return
    fi
    ok "Card service may use the reader"
  fi

  command -v opensc-tool >/dev/null || return 0
  # Over SSH, Ubuntu only lets administrators use the card reader. The installer
  # already has the password, so it can look as an administrator.
  if [ "$AFTER_INSTALL" = 1 ]; then mode=as-root; fi
  # A reader needs a few seconds after the card service restarts.
  if [ -n "$usb" ]; then tries=6; fi
  for ((i = 1; i <= tries; i++)); do
    pcsc=$(list_pcsc_readers $mode)
    if grep -q '^Yes' <<<"$pcsc"; then break; fi
    if [ "$i" -lt "$tries" ]; then sleep 1; fi
  done

  if [ -z "$pcsc" ]; then
    if [ -z "$usb" ]; then
      note "No card reader is plugged in" "Plug in the reader and run: bash verify.sh"
    elif [ -n "${SSH_CONNECTION:-}" ] && [ "$mode" != as-root ]; then
      note "The reader cannot be checked over a remote connection" "Run this on the computer itself."
    else
      explain_reader_problem
    fi
    return
  fi

  while IFS='|' read -r _ name; do ok "Reader works: $name"; done <<<"$pcsc"
  if grep -q '^Yes' <<<"$pcsc"; then
    ok "A card is inserted and answers"
  else
    note "No card found in the reader" \
      "Insert the ID card with the chip going in first." \
      "If it is already in: take it out, wipe the chip with a soft cloth, and push it in fully."
  fi
}

run_checks() {
  FAILED=0 NOTED=0 REPAIRABLE=0
  check_os
  check_packages
  check_digidoc
  check_service
  check_driver
  check_reader
}

main() {
  local fix=ask answer
  case "${1:-}" in
    '') ;;
    --fix) fix=yes ;;
    --after-install) fix=no AFTER_INSTALL=1 ;;
    -h | --help)
      printf 'Usage: bash verify.sh [--fix]\n\nChecks the ID-card setup. With --fix, repairs problems without asking first.\n'
      exit 0 ;;
    *) printf 'Usage: bash verify.sh [--fix]\n' >&2; exit 64 ;;
  esac

  step "Estonian ID card check"
  run_checks

  if [ "$REPAIRABLE" = 1 ] && [ "$fix" = ask ] && [ -t 0 ]; then
    printf '\nThis can probably be repaired now. Repair it? [Y/n] '
    read -r answer || answer=n
    case "$answer" in '' | [Yy]*) fix=yes ;; esac
  fi
  if [ "$REPAIRABLE" = 1 ] && [ "$fix" = yes ]; then
    step "Repairing (enter your computer password if asked)"
    repair_readers || true
    AFTER_INSTALL=1
    step "Checking again"
    run_checks
  elif [ "$REPAIRABLE" = 1 ] && [ "$fix" = ask ]; then
    printf '\nTo repair this, run: bash verify.sh --fix\n'
  fi

  if [ "$FAILED" = 1 ]; then
    printf '\n%sSomething still needs attention.%s See FAIL above.\n' "$C_RED" "$C_OFF"
    exit 1
  elif [ "$NOTED" = 1 ]; then
    printf '\n%sThe software is ready.%s See NOTE above.\n' "$C_YELLOW" "$C_OFF"
    exit 2
  fi
  printf '\n%sEverything works.%s Open DigiDoc4 to use the ID card.\n' "$C_GREEN" "$C_OFF"
}

main "$@"
