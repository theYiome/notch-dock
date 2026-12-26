# The macOS settings Notch Dock works best with. Used by install.sh and uninstall.sh.
app="/Applications/Notch Dock.app"
saved="${NOTCHDOCK_SAVED:-$HOME/Library/Application Support/Notch Dock/settings before}" # One small file per setting.
macos=${$(sw_vers -productVersion)%%.*}
dock_changed=

typeset -A domain type value why
domain=(autohide com.apple.dock   autohide-delay com.apple.dock   MenuBarShowMenuItemsOnHover -g)
type=(  autohide -bool            autohide-delay -float           MenuBarShowMenuItemsOnHover -bool)
value=( autohide 1                autohide-delay 1000             MenuBarShowMenuItemsOnHover 1)
why=(
    autohide "hides the normal Dock"
    autohide-delay "keeps it hidden when the pointer touches the screen edge"
    MenuBarShowMenuItemsOnHover "shows an app's menus only when the pointer is at the top"
)

now() { defaults read $domain[$1] $1 2>/dev/null || echo unset }
write() {
    local new=$2
    [[ $type[$1] == -bool ]] && { (( new )) && new=true || new=false } # Reads give 1 or 0, writes want words.
    defaults write $domain[$1] $1 $type[$1] $new
    [[ $domain[$1] == -g ]] || dock_changed=1
}

# Saves the old value once, then sets ours.
change() {
    local old=$(now $1)
    [[ $old == $value[$1] ]] && return
    mkdir -p "$saved"
    [[ -e $saved/$1 ]] || echo $old > "$saved/$1"
    write $1 $value[$1]
    echo "Changed $1: $old -> $value[$1] ($why[$1])"
}
# Puts the old value back, unless it was changed again since.
restore() {
    [[ -e $saved/$1 ]] || return 0
    local old=$(<"$saved/$1")
    [[ $(now $1) == $value[$1] ]] || { echo "Left $1 alone: it was changed after installing"; return 0 }
    if [[ $old == unset ]]; then
        defaults delete $domain[$1] $1
        [[ $domain[$1] == -g ]] || dock_changed=1
    else write $1 $old; fi
    echo "Restored $1: $old"
}

restart_dock() { [[ -z $dock_changed ]] || killall Dock }
quit_app() {
    pkill -x NotchDock || return 0
    for i in {1..20}; do pgrep -x NotchDock >/dev/null || return 0; sleep 0.1; done
}
