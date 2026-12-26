# Notch Dock

Your Dock, in the menu bar. Notch Dock shows your pinned and running apps on both sides of the MacBook notch, so the normal Dock can stay hidden and the screen is all yours.

- Uses the default Dock's own list of pinned apps. Change it in either place and both follow.
- Dots under an icon show open windows (up to three), a dash means running without windows, faded means closed.
- Drag to reorder, pin, unpin, or open files with an app. Command-, Option- and Command-Option-click work as in the Dock.
- Downloads and Trash, with drag and drop in and out.
- Gets out of the way when you reach for an app's menus.
- Works without the Accessibility permission. If you allow it, right-click shows each app's full Dock menu, and badges appear.

## Build

You need macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`). Developed and tested on macOS 27.

```sh
./build.sh
cp -R "build/Notch Dock.app" /Applications/
open "/Applications/Notch Dock.app"
```

The app is signed for your own Mac only, so macOS asks for folder access again after each build.

## Make room

```sh
# Show an app's menus only when the pointer is at the top (macOS 27, undocumented).
# Without it the left side stays short, to leave room for the menus.
defaults write -g MenuBarShowMenuItemsOnHover -bool true

# Keep the normal Dock out of sight. To undo, delete autohide-delay and turn autohide off.
defaults write com.apple.dock autohide -bool true
defaults write com.apple.dock autohide-delay -float 1000
killall Dock
```

## Good to know

- Changing pins restarts the Dock process, because the Dock only reads its list when it starts.
- Two features use private macOS calls: counting windows, and staying still while desktops slide. If Apple removes them, the dots disappear and the icons slide along. Nothing else depends on them.
