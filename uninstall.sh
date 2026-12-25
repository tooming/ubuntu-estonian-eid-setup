#!/usr/bin/env bash
# Removes the Estonian ID-card software. Your documents are not touched.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"

main() {
  local answer p present=()
  if [ "$(id -u)" -eq 0 ]; then die "Run this as your normal user, without sudo."; fi
  case "${1:-}" in
    --yes) ;;
    '')
      printf 'Remove DigiDoc4 and the ID-card software from this computer? [y/N] '
      read -r answer || answer=n
      case "$answer" in [Yy]*) ;; *) echo "Nothing was changed."; exit 0 ;; esac ;;
    *) printf 'Usage: bash uninstall.sh [--yes]\n' >&2; exit 64 ;;
  esac

  step "Removing the ID-card software"
  for p in open-eid qdigidoc4 web-eid web-eid-native web-eid-firefox web-eid-chrome \
    libdigidocpp-tools libdigidocpp1 libdigidocpp-common; do
    if package_installed "$p"; then present+=("$p"); fi
  done
  if [ "${#present[@]}" -gt 0 ]; then apt_get purge -y "${present[@]}"; fi

  as_root rm -f "$ROOT$RIA_LIST" "$ROOT$RIA_KEYRING"
  if [ -e "$ROOT$FALLBACK_RULE" ]; then
    as_root rm -f "$ROOT$FALLBACK_RULE"
    as_root udevadm control --reload
  fi

  ok "Removed"
  info "Kept, because other programs may use them: pcscd, libccid, pcsc-tools, opensc."
  info "To remove those too: sudo apt remove pcscd libccid pcsc-tools opensc opensc-pkcs11"
}

main "$@"
