#!/bin/bash
# One-time setup for a parent's new iMac. Run AT the iMac, in Terminal, logged in as your admin account.
#   bash setup-imac.sh [--dry-run] MAC-NAME PARENT-SHORT-USERNAME [EXTRA-APP ...]
# EXTRA-APP: libreoffice, microsoft-office or vlc. To allow another, add a line to extra_path below.
# Safe to re-run: finished steps are skipped or set to the same value.
# --dry-run prints the commands that would change something, and runs none of them.
# Never put a password or private key in this file: it is in a public GitHub repo.

# Paste the one line from ~/.ssh/parents_ed25519.pub (the PUBLIC half) between the quotes.
PUBKEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIg/zoL/eSXLNDVD6ReBBlz0aJnMJnHUGOjAerh1z9wk parents-macs'

DRY=0
if [ "${1:-}" = "--dry-run" ]; then DRY=1; shift; fi
NAME=${1:-}; PARENT=${2:-}; ME=$(id -un)
if [ $# -gt 2 ]; then EXTRAS=("${@:3}"); else EXTRAS=(); fi
# Homebrew name -> an app it installs, used to see whether it is already here
extra_path() {
  case "$1" in
    libreoffice)      echo /Applications/LibreOffice.app ;;
    microsoft-office) echo "/Applications/Microsoft Word.app" ;;
    vlc)              echo /Applications/VLC.app ;;
    *) return 1 ;;
  esac
}
fails=0

say()  { printf '\n== %s\n' "$*"; }
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fails=$((fails + 1)); }
die()  { printf 'STOP: %s\n' "$*" >&2; exit 2; }
run()  { if [ "$DRY" = 1 ]; then printf '  would run: %s\n' "$*"; else "$@"; fi; }
# verify LABEL EXPECTED ACTUAL
verify() {
  [ "$DRY" = 1 ] && return
  if [ "$3" = "$2" ]; then ok "$1: $3"; else bad "$1: expected '$2', got '$3'"; fi
}

# Runs as the account that will own the file. $1 = home folder, $2 = public key line
ADD_KEY='
  umask 077
  mkdir -p "$1/.ssh" && chmod 700 "$1/.ssh" || exit 1
  f="$1/.ssh/authorized_keys"
  touch "$f" && chmod 600 "$f" || exit 1
  grep -qxF -- "$2" "$f" && exit 0
  [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ] && echo >> "$f"
  printf "%s\n" "$2" >> "$f"
'

# ---- Checks before touching anything
[ -n "$NAME" ] && [ -n "$PARENT" ] || die "usage: bash setup-imac.sh [--dry-run] MAC-NAME PARENT-SHORT-USERNAME [EXTRA-APP ...]"
for x in ${EXTRAS[@]+"${EXTRAS[@]}"}; do extra_path "$x" >/dev/null || die "unknown extra app '$x'"; done
case "$NAME" in *[!A-Za-z0-9-]*|-*|*-) die "MAC-NAME: letters, digits and inner hyphens only" ;; esac
[ "$(id -u)" -ne 0 ] || die "run this as your own account, without sudo"
id "$PARENT" >/dev/null 2>&1 || die "no account named '$PARENT' here. Accounts: $(dscl . -list /Users UniqueID | awk '$2 >= 501 {printf "%s ", $1}')"
[ "$PARENT" != "$ME" ] || die "give the parent's username, and run this logged in as your admin account"
if [ "$DRY" = 0 ]; then
  id -Gn | tr ' ' '\n' | grep -qx admin || die "$ME is not an administrator"
  system_profiler SPHardwareDataType | grep -q 'Model Name: iMac' || die "this is not an iMac"
  case "$PUBKEY" in ''|'ssh-ed25519 '*) ;; *) die "PUBKEY must be one ssh-ed25519 public key line" ;; esac
  sudo -v || die "admin password not accepted"
fi

cd / || exit 2   # sudo -u PARENT cannot read this folder if it is in your home

say "Name"
run sudo scutil --set ComputerName "$NAME"
run sudo scutil --set LocalHostName "$NAME"
verify "computer name" "$NAME" "$(scutil --get ComputerName)"
verify "local hostname" "$NAME" "$(scutil --get LocalHostName)"

say "Stay reachable: no automatic sleep, wake for network, restart after a power cut"
run sudo pmset -a sleep 0 womp 1 autorestart 1
for pair in sleep:0 womp:1 autorestart:1; do
  verify "${pair%:*}" "${pair#*:}" "$(pmset -g custom | awk -v k="${pair%:*}" '$1 == k {print $2; exit}')"
done

say "Firewall"
fw=/usr/libexec/ApplicationFirewall/socketfilterfw
run sudo "$fw" --setglobalstate on
if [ "$DRY" = 0 ]; then
  case "$("$fw" --getglobalstate)" in *enabled*|*"State = 1"*|*"State = 2"*) ok "on" ;; *) bad "still off" ;; esac
fi

say "Your SSH key in both accounts, and SSH password login off"
if [ -z "$PUBKEY" ]; then
  bad "PUBKEY is empty in this file, so nothing was done here"
else
  keys=1
  for u in "$ME" "$PARENT"; do
    home=$(dscl . -read "/Users/$u" NFSHomeDirectory | sed 's/^NFSHomeDirectory: //')
    if [ "$DRY" = 1 ]; then echo "  would add the key to $home/.ssh/authorized_keys"
    elif sudo -u "$u" -H bash -c "$ADD_KEY" _ "$home" "$PUBKEY"; then ok "key in $u's account"
    else bad "could not add the key to $u's account"; keys=0; fi
  done
  conf=/etc/ssh/sshd_config.d/000-keyonly.conf
  if [ "$DRY" = 1 ]; then echo "  would write $conf"
  elif [ "$keys" = 0 ]; then bad "password login left as it was, because a key is missing"
  elif printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' | sudo tee "$conf" >/dev/null; then ok "wrote $conf"
  else bad "could not write $conf"; fi
fi

say "Homebrew"
brew=/opt/homebrew/bin/brew
if [ -x "$brew" ]; then ok "already installed"
elif [ "$DRY" = 1 ]; then echo "  would run the official installer from https://github.com/Homebrew/install"
else
  tmp=$(mktemp)
  curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o "$tmp" && /bin/bash "$tmp"
  rm -f "$tmp"
  if [ -x "$brew" ]; then ok "installed"; else bad "install failed; re-run this script"; fi
fi

say "Apps"
# An app that is already here (for example, migrated from a laptop) is left alone.
app() {
  if [ -e "$2" ]; then ok "$1: already here"; return; fi
  run "$brew" install --cask "$1"
  [ "$DRY" = 1 ] && return
  if [ -e "$2" ]; then ok "$1: installed"; else bad "$1: not installed; re-run this script"; fi
}
if [ -x "$brew" ] || [ "$DRY" = 1 ]; then
  app tailscale-app /Applications/Tailscale.app
  app google-chrome "/Applications/Google Chrome.app"
  app zoom /Applications/zoom.us.app
  for x in ${EXTRAS[@]+"${EXTRAS[@]}"}; do app "$x" "$(extra_path "$x")"; done
  # Backblaze's cask only downloads its installer, which you open by hand to sign in.
  if [ -e /Applications/Backblaze.app ]; then ok "backblaze: already here"
  else
    run "$brew" install --cask backblaze
    bz=$(find /opt/homebrew/Caskroom/backblaze -maxdepth 2 -name 'Backblaze Installer.app' 2>/dev/null | head -1)
    if [ "$DRY" = 0 ]; then
      if [ -n "$bz" ]; then ok "backblaze: installer downloaded"; else bad "backblaze: installer not found"; fi
    fi
  fi
fi
[ -d /Applications/Tailscale.app/Contents/_MASReceipt ] &&
  bad "Tailscale here is the App Store version. Delete it, then re-run this script"

say "For your information (nothing changed)"
printf '  secure token for %s: %s\n' "$ME" "$(sysadminctl -secureTokenStatus "$ME" 2>&1 | grep -oE 'ENABLED|DISABLED' | head -1)"
if id -Gn "$PARENT" | tr ' ' '\n' | grep -qx admin; then echo "  $PARENT is an administrator"; else echo "  $PARENT is a standard user"; fi
fv=$(fdesetup status | head -1)
printf '  %s\n' "$fv"
case "$fv" in *"is On"*) [ "$DRY" = 1 ] || bad "FileVault should be off here. Turn it off in Privacy & Security" ;; esac

say "Still by hand (see the checklist)"
cat <<LIST
  1. FileVault off (macOS can turn it on during setup). If $PARENT should be a standard user, change that only if the token above says ENABLED.
  2. Sharing: Screen Sharing for $ME only. Remote Login for $ME and $PARENT, with full disk access.
  3. In $PARENT's login: open Tailscale, approve it, sign in. Open Chrome and Zoom once.
  4. In $PARENT's login, open the Backblaze installer:
     open "${bz:-/Applications/Backblaze.app}"
LIST

if [ "$fails" -gt 0 ]; then printf '\n%s item(s) marked FAIL above.\n' "$fails"; exit 1; fi
printf '\nDone, no failures.\n'
