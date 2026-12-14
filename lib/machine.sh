#!/usr/bin/env bash
# The commands. bin/sandbox sources this after the other libraries.

# shellcheck disable=SC2154

# shellcheck source=../os/windows/create.sh
source "$root/os/windows/create.sh"
# shellcheck source=../os/ubuntu/create.sh
source "$root/os/ubuntu/create.sh"
# shellcheck source=../os/macos/create.sh
source "$root/os/macos/create.sh"

base_dir() { echo "$bases_dir/$1"; }

base_exists() {
    if [[ "$1" == macos ]]; then
        [[ -f "$(base_dir macos)/base.env" ]] && tart_exists "$macos_base"
    else
        [[ -f "$(base_dir "$1")/base.env" && -f "$(base_dir "$1")/disk.qcow2" ]]
    fi
}

# Reads a base's settings into base_* variables.
load_base() {
    base_exists "$1" || die "There's no $1 base yet. Build it once: sandbox create $1"
    # shellcheck source=/dev/null
    source "$(base_dir "$1")/base.env"
}

# Writes a machine's settings, for load_machine.
save_machine() {
    {
        printf 'machine_os=%q\n' "$machine_os"
        printf 'machine_kind=%q\n' "$machine_kind"
        printf 'machine_host=%q\n' "$machine_host"
        printf 'machine_port=%q\n' "$machine_port"
        printf 'machine_user=%q\n' "$machine_user"
        printf 'machine_vnc=%q\n' "${machine_vnc:-}"
        printf 'machine_started=%q\n' "${machine_started:-}"
    } >"$machine_dir/machine.env"
}

machine_alive() {
    if [[ "$machine_kind" == tart ]]; then
        tart_running "$machine_name"
    else
        qemu_running "$machine_dir"
    fi
}

# The settings a test harness reads, as shell exports.
print_env() {
    printf 'export TEST_MACHINE_OS=%q\n' "$machine_os"
    printf 'export TEST_MACHINE_HOST=%q\n' "$machine_host"
    printf 'export TEST_MACHINE_PORT=%q\n' "$machine_port"
    printf 'export TEST_MACHINE_USER=%q\n' "$machine_user"
    printf 'export TEST_MACHINE_KEY=%q\n' "$ssh_key"
    printf 'export TEST_MACHINE_KNOWN_HOSTS=%q\n' "$machine_dir/known_hosts"
    printf 'export SANDBOX_MACHINE=%q\n' "$machine_name"
}

# Waits until the desktop user's session is up, so `desktop` has somewhere to run.
wait_for_desktop() {
    local deadline=$((SECONDS + ${1:-300})) check
    case "$machine_os" in
        windows) check='if (Get-Process explorer -ErrorAction SilentlyContinue) { exit 0 } else { exit 1 }' ;;
        macos) check='pgrep -x Dock >/dev/null' ;;
        ubuntu) check='pgrep -u "$(id -u)" -x gnome-shell >/dev/null' ;;
    esac
    until machine_ssh "$check" >/dev/null 2>&1; do
        ((SECONDS < deadline)) || die "The desktop session didn't start within ${1:-300} seconds. sandbox screenshot shows the screen."
        sleep 5
    done
}

cmd_create() {
    local os="${1:-}" replace=false sip=on
    require_one_of "$os" "The OS" "${oses[@]}"
    shift
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --replace) replace=true; shift ;;
            --sip) sip="${2:-}"; require_one_of "$sip" "--sip" on off; shift 2 ;;
            *) die "create doesn't take $1." ;;
        esac
    done
    [[ "$sip" == on || "$os" == macos ]] || die "--sip is for macOS."
    host_supports "$os"
    if base_exists "$os" && ! $replace; then
        die "The $os base exists already. Rebuild it with: sandbox create $os --replace"
    fi
    local name
    for name in $(machine_names); do
        load_machine "$name"
        [[ "$machine_os" != "$os" ]] || die "Copy $name of the $os base is up. Take it down first: sandbox down --name $name"
    done
    ensure_key
    mkdir -p "$bases_dir" "$cache_dir"
    remove_stale_builds "$os"
    case "$os" in
        windows) create_windows ;;
        ubuntu) create_ubuntu ;;
        macos) create_macos "$sip" ;;
    esac
}

# Deletes what an earlier create of this OS left when it failed, unless that create is still running.
remove_stale_builds() {
    local os="$1" dir vm
    for dir in "$bases_dir/$os".partial.*; do
        [[ -d "$dir" ]] || continue
        if qemu_running "$dir"; then
            die "Another create of the $os base is running, in $dir."
        fi
        log "Deleting a failed build: $dir"
        chmod -R u+w "$dir"
        remove_tree "$dir"
    done
    if [[ "$os" == macos ]] && command -v tart >/dev/null; then
        for vm in $(tart list --source local --format json | python3 -I -c 'import json, sys; [print(v["Name"]) for v in json.load(sys.stdin) if v["Name"].startswith("sandbox-macos-build-")]'); do
            tart_running "$vm" && die "Another create of the macOS base is running, as $vm."
            log "Deleting a failed build: Tart VM $vm"
            tart delete "$vm"
        done
    fi
}

# Moves a finished QEMU base into place, replacing an older one.
install_base() {
    local os="$1" partial="$2" final old
    final="$(base_dir "$os")"
    chmod a-w "$partial/disk.qcow2"
    if [[ -d "$final" ]]; then
        old="$final.old.$$"
        mv "$final" "$old"
        chmod -R u+w "$old"
        remove_tree "$old"
    fi
    mv "$partial" "$final"
    # Copies keep the base's path as their backing file.
    log "The $os base is ready: $final"
}

cmd_up() {
    local os="${1:-}"
    require_one_of "$os" "The OS" "${oses[@]}"
    shift
    parse_machine_options "$@"
    [[ ${#rest[@]} -eq 0 ]] || die "up doesn't take ${rest[*]}."
    host_supports "$os"
    load_base "$os"
    local memory
    memory="$(vm_memory_mb "$os")"
    check_host "$memory" 10
    ensure_key

    machine_name="$(new_machine_name "$os" "$name")"
    machine_dir="$machines_dir/$machine_name"
    [[ ! -e "$machine_dir" ]] || die "Machine $machine_name exists already."
    if [[ -n "$user" && "$os" != windows ]]; then
        die "--user picks the desktop user on Windows; $os copies have one user, $base_user."
    fi
    mkdir -p "$machine_dir"
    machine_os="$os"
    machine_user="${user:-$base_user}"
    machine_started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    if [[ "$os" == macos ]]; then
        machine_kind=tart
        log "Cloning $macos_base to $machine_name"
        tart clone "$macos_base" "$machine_name"
        tart set "$machine_name" --memory "$memory" --cpu "$(vm_cpus)"
        machine_port=22
        machine_host=pending
        save_machine
        tart_start "$machine_name" "$machine_dir/tart.log"
        machine_host="$(tart ip --wait 180 "$machine_name")" || die "The VM got no address. See $machine_dir/tart.log."
        save_machine
    else
        machine_kind=qemu
        local base
        base="$(base_dir "$os")"
        qemu-img create -q -f qcow2 -F qcow2 -b "$base/disk.qcow2" "$machine_dir/disk.qcow2"
        cp "$base/efi-vars.fd" "$machine_dir/efi-vars.fd"
        machine_host=127.0.0.1
        machine_port="$(free_port 2201)"
        machine_vnc="$(free_vnc_display)"
        save_machine
        log "Starting $machine_name (SSH 127.0.0.1:$machine_port, VNC 127.0.0.1:$((5900 + machine_vnc)))"
        qemu_start "$machine_dir" "$os" "$machine_dir/disk.qcow2" "$machine_dir/efi-vars.fd" \
            "$machine_port" "$machine_vnc" "$memory"
    fi

    wait_for_ssh 600 machine_alive
    if [[ "$os" == windows && "$machine_user" != "$base_user" ]]; then
        windows_switch_desktop_user "$machine_user"
    fi
    wait_for_desktop 300
    log "$machine_name is up. sandbox down --name $machine_name deletes it."
    print_env
}

cmd_down() {
    local all=false names=() name_arg=
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --all) all=true; shift ;;
            --name) name_arg="${2:?--name takes a name}"; shift 2 ;;
            *) die "down doesn't take $1." ;;
        esac
    done
    if $all; then
        while IFS= read -r line; do [[ -n "$line" ]] && names+=("$line"); done < <(machine_names)
        [[ ${#names[@]} -gt 0 ]] || { log "No machines are up."; return 0; }
    else
        pick_machine "$name_arg"
        names=("$machine_name")
    fi
    local each
    for each in "${names[@]}"; do
        load_machine "$each"
        log "Deleting $machine_name"
        if [[ "$machine_kind" == tart ]]; then
            # A throwaway copy's state isn't kept, so it's stopped rather than shut down.
            tart_delete "$machine_name"
        elif qemu_running "$machine_dir"; then
            qmp "$machine_dir" '{"execute": "quit"}' >/dev/null 2>&1 || kill "$(cat "$machine_dir/qemu.pid")"
            qemu_wait_exit "$machine_dir" 30 || die "QEMU didn't exit. Its pid is in $machine_dir/qemu.pid."
        fi
        remove_tree "$machine_dir"
        if [[ -e "$machine_dir" ]] || { [[ "$machine_kind" == tart ]] && tart_exists "$machine_name"; }; then
            die "$machine_name wasn't deleted completely."
        fi
    done
}

cmd_ssh() {
    parse_machine_options "$@"
    pick_machine "$name"
    [[ -z "$user" ]] || SSH_USER="$user"
    local options=()
    while IFS= read -r line; do options+=("$line"); done < <(ssh_options)
    if [[ ${#rest[@]} -eq 0 ]]; then
        exec ssh -t "${options[@]}" "${SSH_USER:-$machine_user}@$machine_host"
    fi
    exec ssh "${options[@]}" "${SSH_USER:-$machine_user}@$machine_host" "${rest[@]}"
}

cmd_copy() {
    parse_machine_options "$@"
    pick_machine "$name"
    [[ -z "$user" ]] || SSH_USER="$user"
    [[ ${#rest[@]} -ge 2 ]] || die "Usage: sandbox copy [--name N] [-r] <from> <to>"
    machine_copy "${rest[@]}"
}

cmd_desktop() {
    local timeout=600
    parse_machine_options "$@"
    set -- "${rest[@]}"
    if [[ "${1:-}" == --timeout ]]; then
        timeout="${2:?--timeout takes seconds}"
        shift 2
    fi
    [[ $# -ge 1 ]] || die "Usage: sandbox desktop [--name N] [--timeout S] <command>"
    [[ "$timeout" =~ ^[0-9]+$ ]] || die "--timeout takes a number of seconds."
    pick_machine "$name"
    local command="$*"
    case "$machine_os" in
        windows)
            machine_ssh 'New-Item -Force -ItemType Directory .sandbox | Out-Null'
            machine_copy "$root/os/windows/desktop.ps1" vm:.sandbox/desktop.ps1
            # Windows runs no scripts by default, so this process allows them. A single-quoted
            # PowerShell string takes everything literally but '.
            machine_ssh "Set-ExecutionPolicy -Scope Process Bypass -Force; \$ErrorActionPreference = 'Stop'; & \"\$HOME\\.sandbox\\desktop.ps1\" -Command '${command//\'/\'\'}' -Seconds $timeout; exit \$LASTEXITCODE"
            ;;
        macos)
            machine_ssh 'mkdir -p .sandbox'
            machine_copy "$root/os/macos/desktop.sh" vm:.sandbox/desktop.sh
            machine_ssh "/bin/bash .sandbox/desktop.sh $timeout $(printf %q "$command")"
            ;;
        ubuntu)
            # The user's service manager has the graphical session's environment.
            machine_ssh "export XDG_RUNTIME_DIR=/run/user/\$(id -u); timeout $timeout systemd-run --user --quiet --wait --pipe --collect --working-directory=\$HOME /bin/sh -c $(printf %q "$command")"
            ;;
    esac
}

cmd_screenshot() {
    parse_machine_options "$@"
    pick_machine "$name"
    local file="${rest[0]:-$PWD/$machine_name-$(date +%H%M%S).png}"
    [[ "$file" == /* ]] || file="$PWD/$file"
    machine_alive || die "$machine_name isn't running."
    case "$machine_kind" in
        qemu) qemu_screenshot "$machine_dir" "$file" ;;
        tart)
            machine_ssh 'screencapture -x /tmp/sandbox-screen.png'
            machine_copy vm:/tmp/sandbox-screen.png "$file"
            machine_ssh 'rm -f /tmp/sandbox-screen.png'
            ;;
    esac
    echo "$file"
}

cmd_env() {
    parse_machine_options "$@"
    pick_machine "$name"
    print_env
}

cmd_status() {
    local os name size
    echo "Bases ($bases_dir):"
    for os in "${oses[@]}"; do
        if [[ "$os" == macos ]]; then
            if command -v tart >/dev/null && base_exists macos; then
                # shellcheck source=/dev/null
                source "$(base_dir macos)/base.env"
                printf '  %-8s Tart VM %s, user %s, SIP %s, built %s\n' macos "$macos_base" "$base_user" "$base_sip" "$base_created"
            else
                printf '  %-8s none\n' macos
            fi
        elif base_exists "$os"; then
            # shellcheck source=/dev/null
            source "$(base_dir "$os")/base.env"
            size="$(du -sh "$(base_dir "$os")" | cut -f1)"
            printf '  %-8s %s, user %s, built %s\n' "$os" "$size" "$base_user" "$base_created"
        else
            printf '  %-8s none\n' "$os"
        fi
    done
    echo "Copies:"
    local any=false
    for name in $(machine_names); do
        any=true
        load_machine "$name"
        local state=stopped
        machine_alive && state=running
        echo "  $machine_name  $machine_os  $state  ssh $machine_user@$machine_host:$machine_port  since $machine_started"
    done
    $any || echo "  none"
    echo "Running VMs on this host (any):"
    running_vms | sed 's/^/  /'
    echo "Docker: $(docker_running || echo 'not running')"
    echo "Memory free: $(available_memory_mb) MB of $(host_memory_mb) MB. Disk free: $(available_disk_gb) GB."
}
