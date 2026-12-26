# Notch Dock

Your Dock, in the menu bar. Notch Dock shows your apps left of the MacBook notch and your folders, Recents and Trash right of it, so the normal Dock can stay hidden and the screen is all yours. On a screen without a notch it is one centered dock.

- Uses the default Dock's own lists of pinned apps and folders. Change them in either place and both follow.
- When the apps would reach the current app's name, the last ones continue on the right.
- Dots under an icon show open windows (up to three), a dash means running without windows, faded means closed.
- Drag to reorder, pin, unpin, or open files with an app. Command-, Option- and Command-Option-click work as in the Dock.
- Folders and Recents open in a panel that grows out of the icon. Drag files in and out, or drop a folder between two icons to pin it.
- Works on every screen that has a menu bar.
- Gets out of the way when you reach for an app's menus.
- Works without the Accessibility permission. If you allow it, right-click shows each app's full Dock menu, and badges appear.

## Keys in a folder panel

| Key | Does |
|---|---|
| Arrows, Home, End, or typing a name | Choose |
| Space | Preview with Quick Look; the arrows then show the next file |
| Return | Open; folders open in place |
| Command-Up | Back |
| Tab, Shift-Tab | Next or previous pinned folder |
| Command-Delete | Move to Trash |
| Escape | Close |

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
# Without it Notch Dock leaves room for menus of a usual length.
defaults write -g MenuBarShowMenuItemsOnHover -bool true

# Keep the normal Dock out of sight. To undo, delete autohide-delay and turn autohide off.
defaults write com.apple.dock autohide -bool true
defaults write com.apple.dock autohide-delay -float 1000
killall Dock
```

## Good to know

- Changing pins or folders restarts the Dock process, because the Dock only reads its list when it starts.
- Two features use private macOS calls: counting windows, and staying still while desktops slide. If Apple removes them, the dots disappear and the icons slide along. Nothing else depends on them.
