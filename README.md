<img src="Icon/icon.png" width="128" alt="">

# Notch Dock

Your Dock, in the menu bar. Notch Dock shows your apps left of the MacBook notch and your folders, Recents and Trash right of it, so the normal Dock can stay hidden and the screen is all yours. On a screen without a notch it is one centered dock.

- Uses the default Dock's own lists of pinned apps and folders. Change them in either place and both follow.
- When the apps would reach the current app's name, the last ones continue on the right.
- Click an app to open it. Click it again to put its window away.
- Dots under an icon show open windows (up to three), a dash means running without windows, faded means closed.
- Drag to reorder, pin, unpin, or open files with an app. Command-, Option- and Command-Option-click work as in the Dock.
- Folders and Recents open in a panel that grows out of the icon. Drag files in and out, or drop a folder between two icons to pin it.
- Works on every screen that has a menu bar.
- Dims in full screen until you point at the top of the screen, and shows the time and battery meanwhile, since macOS hides them there. Arrows in the corners show which apps are on the next desktop to each side.
- Gets out of the way when you reach for an app's menus.
- Works without the Accessibility permission. If you allow it, you also get an app's windows and "New…" commands on right-click, unread badges, and real minimizing (see below).

## Keys in a folder panel

| Key | Does |
|---|---|
| Arrows, Home, End, or typing a name | Choose |
| Space | Preview with Quick Look; the arrows then show the next file |
| Return | Open; folders open in place, and the last item opens the folder in Finder |
| Left on the first item, or Command-Up | Back to the folder before; the arrow at the top left lights up when Left does this |
| Tab, Shift-Tab | Next or previous pinned folder |
| Command-Delete | Move to Trash; a disk is ejected |
| Escape | Close |

## Install

You need macOS 14 or later, an admin account and Apple's Command Line Tools. If the tools are missing, run `xcode-select --install` and wait for it to finish. Developed and tested on macOS 27 only.

```sh
git clone https://github.com/theYiome/notch-dock.git
cd notch-dock
./install.sh
```

This builds the app on your Mac, puts it in `/Applications`, changes the settings below, restarts the Dock and opens Notch Dock. The first launch adds it to your login items. To update, run `git pull && ./install.sh`; settings you changed back yourself stay that way.

macOS asks for access the first time you open a folder such as Downloads. It asks once: the installer makes a certificate for your Mac and signs every update with it, so macOS keeps the permissions. The certificate is in `~/Library/Application Support/Notch Dock/signing.keychain-db`, apart from your own keychain. Programs running under your account could use it to pass as Notch Dock and use what you allowed it: your folders, Finder and Accessibility. If that worries you, don't allow Accessibility, which gives the most.

### What it changes in macOS

| Setting | Value | Why |
|---|---|---|
| `com.apple.dock autohide` | true | Hides the normal Dock |
| `com.apple.dock autohide-delay` | 1000 | Keeps it hidden when the pointer touches the screen edge |
| `MenuBarShowMenuItemsOnHover` (global, macOS 27 only) | true | Shows an app's menus only when the pointer is at the top, so your icons can use that space |

The last two have no switch in System Settings, and Apple doesn't document the last one. Without it Notch Dock still works, but leaves room for menus of a usual length and moves more apps to the right of the notch.

To install only the app and leave every setting alone, use `./install.sh --app-only`.

### Uninstall

```sh
./uninstall.sh
```

Removes the app, its login item, preferences and permissions, and puts the settings back to what they were before. A setting you changed yourself since then is left alone. Your pinned apps and folders stay. Run it while the app is still in `/Applications`: macOS can't remove the login item and permissions of an app that is gone.

Deleted the folder you installed from? Clone it again and run `./uninstall.sh`; the old values are kept in `~/Library/Application Support/Notch Dock`. To go back to the macOS defaults by hand:

```sh
defaults delete com.apple.dock autohide
defaults delete com.apple.dock autohide-delay
defaults delete -g MenuBarShowMenuItemsOnHover
killall Dock
```

## Permissions

Everything on this page works without the Accessibility permission, except:

| | Without | With Accessibility |
|---|---|---|
| Click the app in use | Hides the app with all its windows | Minimizes its front window |
| Right-click an app | Recent files, pinning, hide, quit | Also its windows on this desktop and its "New…" commands (English menus only) |
| Unread badges | Not shown | Shown |

To allow it, right-click an icon and choose Notch Dock > Allow Windows and Badges…. Updating from 2.3 or earlier cancels it one last time: switch Notch Dock off and on in System Settings > Privacy & Security > Accessibility.

The first time you choose Empty Trash, macOS asks whether Notch Dock may control Finder.

## Good to know

- The icons show only while the menu bar does, so don't set it to hide always.
- Changing pins or folders restarts the Dock process, because the Dock only reads its list when it starts.
- Four features use private macOS calls: counting windows, Show All Windows, what happens in full screen (dimming, time, battery and the next desktops), and staying still while desktops slide. If Apple removes them, the dots disappear, that item does nothing, full screen looks like a normal desktop and the icons slide along. Nothing else depends on them.

- Right-click menus don't have the extra items some apps add to their Dock menu, or Assign To. macOS only gives those out by opening the Dock's own menu, which flashes at the Dock's place first.

## Working on it

`./build.sh` runs the tests and builds `build/Notch Dock.app`. There is no Xcode project and nothing to download.

| File | What it does |
|---|---|
| `main.swift` | Decides what goes where, clicks, drags and menus |
| `Views.swift` | Draws the icons and the frosted strips |
| `FolderPanel.swift` | The folder panel, its keys and Quick Look |
| `Layout.swift` | Order of the icons and how they split around the notch |
| `DockPins.swift` | Reads and writes the normal Dock's lists |
| `Files.swift` | Moving, copying and trashing files; Recents |
| `Windows.swift` | Counts and minimizes windows |
| `Access.swift` | What needs Accessibility: an app's windows and commands, badges. Also recent files |
| `Status.swift` | Time, battery and the next desktops, in full screen |
| `SkyLight.swift` | Finds the private macOS calls |
| `FixedLayer.swift` | Keeps the icons still while desktops slide, and knows which desktops there are |
| `Icon/draw.swift` | Draws the app icon |

`"build/Notch Dock.app/Contents/MacOS/NotchDock" --debug` prints the layout whenever it changes. Quit the installed copy first.
