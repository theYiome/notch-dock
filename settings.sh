# The macOS settings Notch Dock works best with. Used by install.sh and uninstall.sh.
app="/Applications/Notch Dock.app"
saved="${NOTCHDOCK_SAVED:-$HOME/Library/Application Support/Notch Dock/settings before}" # One small file per setting.
macos=${$(sw_vers -productVersion)%%.*}
restart="$saved/restart Dock" # Has text in it while the Dock still has to restart, also after an interrupted run.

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
    [[ $type[$1] == -bool ]] && { [[ $new == (1|true|yes) ]] && new=true || new=false } # Reads give 1 or 0, writes want words.
    [[ $domain[$1] == -g ]] || echo needed > "$restart"
    defaults write $domain[$1] $1 $type[$1] $new
}

# Saves the old value once, then sets ours. It counts as saved only when ours is set,
# so a run that failed halfway is not taken for a change of yours.
change() {
    local old=$(now $1) pending="$saved/$1 pending"
    [[ $old != $value[$1] || ! -e $pending ]] || mv "$pending" "$saved/$1"
    [[ $old != $value[$1] ]] || return 0
    [[ ! -e $saved/$1 ]] || { echo "Left $1 at $old: you changed it after installing"; return 0 }
    mkdir -p "$saved"; echo $old > "$pending"
    write $1 $value[$1] || { echo "Could not change $1 ($why[$1])"; return 0 }
    mv "$pending" "$saved/$1"
    echo "Changed $1: $old -> $value[$1] ($why[$1])"
}
# Puts the old value back, unless it was changed again since.
restore() {
    [[ $(now $1) != $value[$1] || ! -e "$saved/$1 pending" ]] || mv "$saved/$1 pending" "$saved/$1"
    if [[ ! -e $saved/$1 ]]; then
        [[ $(now $1) != $value[$1] ]] || echo "Left $1 at $value[$1]: it was already so before installing. The README says how to undo it."
        return 0
    fi
    local old=$(<"$saved/$1")
    [[ $(now $1) == $value[$1] ]] || { echo "Left $1 alone: it was changed after installing"; return 0 }
    if [[ $old == unset ]]; then
        [[ $domain[$1] == -g ]] || echo needed > "$restart"
        defaults delete $domain[$1] $1
    else write $1 $old; fi
    echo "Restored $1: $old"
}

restart_dock() {
    [[ -s $restart ]] || return 0
    if killall Dock; then : > "$restart"; else echo "Run 'killall Dock' to finish."; fi
}
quit_app() {
    pkill -x NotchDock || return 0
    for i in {1..20}; do pgrep -x NotchDock >/dev/null || return 0; sleep 0.1; done
}
