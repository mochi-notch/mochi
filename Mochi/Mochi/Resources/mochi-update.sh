#!/bin/bash
# Runs outside the terminating app. All paths are prepared and verified by AppInstaller.
set -eu
stage=$1 target=$2 backup=$3 result=$4 receipt=$5 parent=$6 mode=$7
swapping=0
# macOS launches an app by its real path, so links in the path are followed before comparing.
program="$(cd "${target%/*}" && pwd -P)/${target##*/}/Contents/MacOS/Mochi"
write_result() { printf '%s\n' "$1" > "$result"; }
# The user's processes running exactly this copy, not everything that mentions its path.
running() {
    /bin/ps -xww -o pid=,comm= | while read -r pid command; do
        if [[ "$command" == "$program" ]]; then printf '%s\n' "$pid"; fi
    done
}
stop_running() {
    local pid
    for pid in $(running); do kill -TERM "$pid" 2>/dev/null; done
    for ((i=0;i<25;i++)); do
        [[ -z "$(running)" ]] && return
        sleep 0.2
    done
    for pid in $(running); do kill -KILL "$pid" 2>/dev/null; done
}
# Every step is tried even if an earlier one fails: stopping halfway could leave no app at all.
recover() {
    trap - ERR
    trap '' HUP INT TERM
    set +e
    # The backup exists only once the installed app has been moved there.
    if [[ "$swapping" == 1 && -d "$backup" ]]; then
        stop_running
        if [[ -e "$target" ]]; then mv "$target" "${stage}.failed.app"; fi
        if [[ ! -e "$target" ]] && mv "$backup" "$target"; then
            write_result "The update did not finish starting. Your previous app was restored."
        else
            write_result "The update did not finish starting, and your previous app could not be put back. It is saved at $backup."
        fi
    else
        write_result "The update could not be installed. Your current app was left untouched."
    fi
    /usr/bin/open "$target"
}
fail() { recover; exit 1; }
trap fail ERR HUP INT TERM
printf '%s\n' ready > "${receipt}.installer-ready"
for ((i=0;i<100;i++)); do
    kill -0 "$parent" 2>/dev/null || break
    sleep 0.1
done
if kill -0 "$parent" 2>/dev/null; then write_result "Mochi did not quit. Installation was cancelled."; exit 1; fi
/usr/bin/codesign --verify --strict "$stage"
if [[ ! -d "$target" || -L "$target" || -e "$backup" ]]; then fail; fi
swapping=1
mv "$target" "$backup"
mv "$stage" "$target"
if [[ "$mode" == rollback ]]; then
    /usr/bin/open "$target"
    outcome="Previous version restored."
else
    /usr/bin/open -n --env "MOCHI_UPDATE_RECEIPT=$receipt" "$target"
    for ((i=0;i<150;i++)); do
        [[ -f "$receipt" ]] && break
        sleep 0.2
    done
    if [[ ! -f "$receipt" ]]; then fail; fi
    sleep 3
    if [[ -z "$(running)" ]]; then fail; fi
    outcome="Update installed successfully. Your previous version is available in Updates."
fi
trap - ERR HUP INT TERM
# Recorded only now, so a failed update never replaces the version there is to go back to.
/usr/bin/defaults write com.mktaher.mochi updateRollbackPath -string "$backup" || true
write_result "$outcome"
