#!/bin/bash
# Runs outside the terminating app. All paths are prepared and verified by AppInstaller.
set -eu
stage=$1 target=$2 backup=$3 result=$4 receipt=$5 parent=$6 mode=$7
changed=0
write_result() { printf '%s\n' "$1" > "$result"; }
recover() {
    trap - ERR HUP INT TERM
    if [[ "$changed" == 1 ]]; then
        /usr/bin/pkill -TERM -f "$target/Contents/MacOS/Mochi" 2>/dev/null || true
        for ((i=0;i<25;i++)); do
            /usr/bin/pgrep -f "$target/Contents/MacOS/Mochi" >/dev/null || break
            sleep 0.2
        done
        if /usr/bin/pgrep -f "$target/Contents/MacOS/Mochi" >/dev/null; then
            /usr/bin/pkill -KILL -f "$target/Contents/MacOS/Mochi" 2>/dev/null || true
        fi
        if [[ -e "$target" ]]; then mv "$target" "${stage}.failed.app"; fi
        /usr/bin/ditto "$backup" "$target"
        /usr/bin/open "$target" || true
        write_result "The update did not finish starting. Your previous app was restored."
    else
        write_result "The update could not be installed. Your current app was left untouched."
        /usr/bin/open "$target" || true
    fi
}
trap recover ERR HUP INT TERM
printf '%s\n' ready > "${receipt}.installer-ready"
for ((i=0;i<100;i++)); do
    kill -0 "$parent" 2>/dev/null || break
    sleep 0.1
done
if kill -0 "$parent" 2>/dev/null; then write_result "Mochi did not quit. Installation was cancelled."; exit 1; fi
/usr/bin/codesign --verify --strict "$stage"
if [[ ! -d "$target" || -L "$target" || -e "$backup" ]]; then recover; exit 1; fi
mv "$target" "$backup"
changed=1
mv "$stage" "$target"
if [[ "$mode" == rollback ]]; then
    /usr/bin/open "$target"
    write_result "Previous version restored."
else
    /usr/bin/open -n --env "MOCHI_UPDATE_RECEIPT=$receipt" "$target"
    for ((i=0;i<150;i++)); do
        [[ -f "$receipt" ]] && break
        sleep 0.2
    done
    if [[ ! -f "$receipt" ]]; then recover; exit 1; fi
    sleep 3
    /usr/bin/pgrep -f "$target/Contents/MacOS/Mochi" >/dev/null
    write_result "Update installed successfully. Your previous version is available in Updates."
fi
changed=0
