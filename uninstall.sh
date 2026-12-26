#!/bin/zsh
# Removes Notch Dock and puts back the macOS settings that install.sh changed.
# Pinned apps and folders belong to the normal Dock and stay as they are.
set -e
cd "${0:a:h}"; source ./settings.sh

quit_app
for name in ${(k)domain}; do restore $name; done
restart_dock
rm -rf "$saved"
rm -f "$HOME/Library/Application Support/Notch Dock/signing.keychain-db" # The certificate made by sign.sh.
defaults delete local.notchdock 2>/dev/null || true
if [[ -d $app ]]; then
    tccutil reset All local.notchdock >/dev/null 2>&1 || true # Folder access and Accessibility. Needs the app to be there still.
    if grep -q -- --remove-login-item "$app/Contents/MacOS/NotchDock"; then "$app/Contents/MacOS/NotchDock" --remove-login-item || true
    else echo "Also remove Notch Dock in System Settings > General > Login Items."; fi # Versions before 2.2 can't do it themselves.
    rm -rf "$app"
    echo "Removed $app"
fi
echo "Notch Dock is gone."
