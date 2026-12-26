#!/bin/zsh
# Removes Notch Dock and puts back the macOS settings that install.sh changed.
# Pinned apps and folders belong to the normal Dock and stay as they are.
set -e
cd "${0:a:h}"; source ./settings.sh

quit_app
if [[ -d $app ]]; then
    "$app/Contents/MacOS/NotchDock" --remove-login-item || true
    rm -rf "$app"
    echo "Removed $app"
fi
for name in ${(k)domain}; do restore $name; done
restart_dock
defaults delete local.notchdock 2>/dev/null || true
tccutil reset All local.notchdock >/dev/null 2>&1 || true # Folder access and Accessibility.
rm -rf "$saved"
echo "Notch Dock is gone."
