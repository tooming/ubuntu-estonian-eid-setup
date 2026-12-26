#!/usr/bin/env bash
# Sets up the Estonian ID card on Ubuntu. Safe to run more than once.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"

usage() {
  cat <<'USAGE'
Usage: bash install.sh

Installs the official Estonian ID-card software (DigiDoc4 and Web eID) and
makes sure the card reader works. You will be asked for your password.
USAGE
}

check_system() {
  step "1/5  Checking this computer"
  if [ "$(id -u)" -eq 0 ]; then
    die "Run this as your normal user, without sudo. It asks for your password when needed."
  fi
  CODENAME=$(supported_codename) || die "This works on Ubuntu 22.04, 24.04 and 26.04.
This computer has: $(os_value PRETTY_NAME)
See https://www.id.ee for other systems."
  if [ "$(dpkg --print-architecture)" != amd64 ]; then
    die "The official ID-card software is only made for Intel and AMD computers.
This computer is: $(dpkg --print-architecture)"
  fi
  ok "$(os_value PRETTY_NAME)"

  command -v sudo >/dev/null || die "The program 'sudo' is missing, so nothing can be installed."
  # "sudo -v" asks for a password even where the user needs none, so try without first.
  if ! sudo -n true 2>/dev/null; then
    info "Enter your computer password if asked. Nothing is shown while you type."
    sudo -v || die "This user may not install software. Use an administrator account."
  fi
  ok "You may install software"
}

# Writes stdin to a system file, but only if that changes it.
write_if_changed() {
  local target="$ROOT$1" new
  new=$(mktemp)
  cat >"$new"
  if ! cmp -s "$new" "$target"; then
    as_root mkdir -p "$(dirname "$target")"
    as_root install -m 0644 "$new" "$target"
  fi
  rm -f "$new"
}

# The same key, file names and contents as RIA's install-open-eid.sh.
# RIA's script itself is not used because it stops to ask questions.
add_repository() {
  step "2/5  Adding the official ID-card software source (RIA)"
  if ! command -v gpg >/dev/null; then
    apt_update
    apt_get install -y gnupg
  fi
  local home found
  home=$(mktemp -d)
  found=$(gpg --homedir "$home" --show-keys --with-colons "$HERE/keys/ria-repository.asc" |
    awk -F: '$1 == "fpr" { print $10; exit }')
  if [ "$found" != "$RIA_FINGERPRINT" ]; then
    rm -rf "$home"
    die "RIA's signing key in this folder is not the expected one. Download this tool again."
  fi
  gpg --homedir "$home" --dearmor <"$HERE/keys/ria-repository.asc" | write_if_changed "$RIA_KEYRING"
  rm -rf "$home"
  printf 'deb [signed-by=%s] %s %s main\n' "$RIA_KEYRING" "$RIA_URL" "$CODENAME" |
    write_if_changed "$RIA_LIST"
  ok "$RIA_URL ($CODENAME)"
}

apt_update() {
  local try
  for try in 1 2 3 4 5 6; do
    if apt_get update; then return 0; fi
    [ "$try" = 6 ] || { info "Ubuntu is busy or offline. Trying again in 20 seconds."; sleep 20; }
  done
  die "Could not get the list of software. Check the internet connection and run this again."
}

install_packages() {
  step "3/5  Installing the software (this can take a few minutes)"
  apt_update
  if ! apt-cache show pcscd >/dev/null 2>&1; then
    info "Turning on Ubuntu's 'universe' software source"
    apt_get install -y software-properties-common
    as_root add-apt-repository -y universe
    apt_update
  fi
  apt_get install -y "${PACKAGES[@]}" ||
    die "The software could not be installed. The reason is in the lines above."
  ok "DigiDoc4, Web eID and the card reader driver are installed"
}

set_up_reader() {
  step "4/5  Setting up the card reader"
  if repair_readers; then
    ok "The card service is ready"
  else
    warn "The card service still cannot open the reader. The check below says more."
  fi
  # RIA's installer does this too. Some older sites need it. Other users of this
  # computer get it by themselves the next time they log in.
  pkcs11-register --skip-chrome=off --skip-firefox=off >/dev/null 2>&1 || true
}

on_exit() {
  if [ "$1" -ne 0 ]; then
    printf '\nNot finished. It is safe to run this again. If it keeps failing, send this\nfile to whoever helps you: %s\n' "$LOG"
  fi
}

main() {
  case "${1:-}" in
    '') ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; exit 64 ;;
  esac

  local log_dir="${XDG_STATE_HOME:-$HOME/.local/state}/ubuntu-estonian-eid-setup"
  mkdir -p "$log_dir"
  LOG="$log_dir/install.log"
  exec > >(tee "$LOG") 2>&1
  trap 'on_exit "$?"' EXIT

  check_system
  add_repository
  install_packages
  set_up_reader

  step "5/5  Checking that everything works"
  local result=0
  bash "$HERE/verify.sh" --after-install || result=$?
  if [ "$result" -eq 1 ]; then
    printf '\nThe software is installed, but something still needs attention (see FAIL above).\n'
    exit 1
  fi
  cat <<'DONE'

Finished. Open "DigiDoc4" from the applications menu and insert the ID card.

To log in to websites with the ID card, also add the Web eID extension to
Firefox. Open this page in Firefox and press "Add to Firefox":
  https://addons.mozilla.org/firefox/addon/web-eid-webextension/
DONE
}

main "$@"
