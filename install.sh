#!/bin/zsh
# Builds Notch Dock, puts it in /Applications, makes room for it in the menu bar and opens it.
#   ./install.sh              everything
#   ./install.sh --app-only   only the app; no macOS setting is changed
# Every setting's old value is saved first, and ./uninstall.sh puts it back.
set -e
cd "${0:a:h}"; source ./settings.sh
case "$1" in ""|--app-only) ;; *) echo "Usage: ./install.sh [--app-only]"; exit 2 ;; esac

(( macos >= 14 )) || { echo "Notch Dock needs macOS 14 or later."; exit 1 }
[[ -w /Applications ]] || { echo "Use an admin account: Notch Dock goes in /Applications."; exit 1 }
if ! xcrun --find swiftc >/dev/null 2>&1; then
    xcode-select --install 2>/dev/null || true
    echo "Apple's Command Line Tools are missing. Finish their installer, then run this again."; exit 1
fi

./build.sh
./sign.sh "build/Notch Dock.app" || echo "Could not sign with a lasting certificate, so macOS will ask for permissions again after an update."
quit_app
rm -rf "$app"
ditto "build/Notch Dock.app" "$app"
echo "Installed $app"

if [[ $1 != --app-only ]]; then
    change autohide
    change autohide-delay
    # Older versions of macOS can't hide the menus, so there Notch Dock leaves room for them.
    (( macos >= 27 )) && change MenuBarShowMenuItemsOnHover
    restart_dock
fi

open "$app"
echo "Notch Dock is running and opens at login. Right-click any icon and choose Notch Dock for its settings."
