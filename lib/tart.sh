#!/usr/bin/env bash
# macOS guests, in Tart. Tart keeps the disks; a throwaway copy is `tart clone` of the base,
# an APFS clone that takes space only for the blocks it changes.

# shellcheck disable=SC2154

readonly macos_base="${name_prefix}macos-base"

need_tart() {
    command -v tart >/dev/null || die "Tart is missing. Install it with: brew install cirruslabs/cli/tart"
}

# Ends the script unless the VM is one sandbox may manage.
tart_guard() {
    [[ "$1" == "$name_prefix"* ]] || die "sandbox manages only Tart VMs named $name_prefix*, not $1."
}

tart_exists() {
    tart get "$1" >/dev/null 2>&1
}

tart_running() {
    tart list --source local --format json |
        python3 -I -c 'import json, sys; sys.exit(not any(v["Name"] == sys.argv[1] and (v.get("State") == "running" or v.get("Running")) for v in json.load(sys.stdin)))' "$1"
}

# Starts a VM detached, with no window. `tart run` stays in the foreground for the VM's life.
#   tart_start <vm> <log file> [tart run options]
tart_start() {
    local vm="$1" log_file="$2"
    shift 2
    tart_guard "$vm"
    nohup tart run --no-graphics --no-audio --no-clipboard "$@" "$vm" >"$log_file" 2>&1 &
    disown
}

# Shuts a VM down from inside, then stops it from outside if it didn't go within two minutes.
tart_shutdown() {
    local vm="$1" deadline
    tart_guard "$vm"
    tart_running "$vm" || return 0
    machine_ssh 'sudo shutdown -h now' >/dev/null 2>&1 || true
    deadline=$((SECONDS + 120))
    while tart_running "$vm"; do
        if ((SECONDS >= deadline)); then
            tart stop "$vm" >/dev/null
            break
        fi
        sleep 3
    done
}

tart_delete() {
    tart_guard "$1"
    [[ "$1" != "$macos_base" ]] || die "Refusing to delete the base here; sandbox create macos --replace rebuilds it."
    tart_exists "$1" || return 0
    tart_running "$1" && tart stop "$1" >/dev/null
    tart delete "$1"
}
