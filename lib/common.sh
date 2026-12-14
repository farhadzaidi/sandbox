#!/usr/bin/env bash
# Settings, messages, and guardrails every command shares. Sourced by bin/sandbox.
#
# Everything sandbox owns lives under SANDBOX_HOME:
#   keys/id_ed25519        the SSH key every machine accepts
#   bases/<os>/            a QEMU base: disk.qcow2 (read-only), efi-vars.fd, base.env
#   machines/<name>/       a throwaway copy: its overlay disk, QEMU's pid and sockets, logs,
#                          known_hosts, and machine.env
#   cache/<os>/            downloads and built install media, reused by the next create
# Tart keeps macOS disks itself, under ~/.tart, as VMs named sandbox-macos-*.

# The variables set here are for the files that source this one.
# shellcheck disable=SC2034

SANDBOX_HOME="${SANDBOX_HOME:-$HOME/VMs/sandbox}"
# Every VM sandbox creates has this prefix, and it refuses to manage any other.
readonly name_prefix=sandbox-
readonly oses=(macos windows ubuntu)

keys_dir="$SANDBOX_HOME/keys"
ssh_key="$keys_dir/id_ed25519"
bases_dir="$SANDBOX_HOME/bases"
machines_dir="$SANDBOX_HOME/machines"
cache_dir="$SANDBOX_HOME/cache"

# Headroom left for the host after a VM takes its memory and disk.
reserve_memory_mb="${SANDBOX_RESERVE_MEMORY_MB:-1024}"
reserve_disk_gb="${SANDBOX_RESERVE_DISK_GB:-10}"

log() { printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
die() {
    printf '%s\n' "$*" >&2
    exit 1
}

# Ends the script unless the first argument is one of the others.
#   require_one_of <value> <what it is> <choices...>
require_one_of() {
    local value="$1" what="$2" choice
    shift 2
    for choice in "$@"; do
        [[ "$value" == "$choice" ]] && return 0
    done
    die "$what must be one of: $*. Got: ${value:-nothing}."
}

# The memory a VM of the given OS gets, in MB: SANDBOX_MEMORY_MB, or what the host can spare.
# The host keeps at least 4 GB plus about 1 GB the VM program itself uses, so an 8 GB host gives
# 3 GB; larger hosts give Windows 6 GB and the others 4 GB. macOS guests can't run with less than
# 4 GB (Apple's floor), so they get that, which still leaves an 8 GB host its 4 GB. A smaller VM
# is slow; a host that swaps freezes, VM and all.
vm_memory_mb() {
    if [[ -n "${SANDBOX_MEMORY_MB:-}" ]]; then
        [[ "$SANDBOX_MEMORY_MB" =~ ^[0-9]+$ ]] || die "SANDBOX_MEMORY_MB must be a number of megabytes."
        echo "$SANDBOX_MEMORY_MB"
        return
    fi
    local spare want=4096
    spare=$(($(host_memory_mb) - 5120))
    [[ "$1" == windows ]] && want=6144
    ((spare < want)) && want=$spare
    [[ "$1" == macos ]] && ((want < 4096 && $(host_memory_mb) >= 8192)) && want=4096
    ((want < 2048)) && die "This host has too little memory for a VM: it needs about 7 GB."
    echo $((want / 512 * 512))
}

# Half the host's CPUs, from 2 to 4: the host keeps the rest.
vm_cpus() {
    if [[ -n "${SANDBOX_CPUS:-}" ]]; then
        [[ "$SANDBOX_CPUS" =~ ^[1-9][0-9]*$ ]] || die "SANDBOX_CPUS must be a whole number."
        echo "$SANDBOX_CPUS"
        return
    fi
    local cpus
    case "$host_os" in
        macos) cpus="$(sysctl -n hw.ncpu)" ;;
        *) cpus="$(nproc)" ;;
    esac
    cpus=$((cpus / 2))
    ((cpus < 2)) && cpus=2
    ((cpus > 4)) && cpus=4
    echo "$cpus"
}

# How many VMs may run at once on this host, counting VMs sandbox didn't start.
max_running() {
    if [[ -n "${SANDBOX_MAX_RUNNING:-}" ]]; then
        echo "$SANDBOX_MAX_RUNNING"
    elif (($(host_memory_mb) <= 16384)); then
        echo 1
    else
        echo 2
    fi
}

host_memory_mb() {
    case "$host_os" in
        macos) echo $(($(sysctl -n hw.memsize) / 1048576)) ;;
        linux) awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo ;;
    esac
}

# Memory the host can hand out without swapping, in MB.
available_memory_mb() {
    case "$host_os" in
        macos)
            local free
            free="$(memory_pressure 2>/dev/null | sed -n 's/^System-wide memory free percentage: \([0-9]*\)%.*/\1/p')"
            [[ -n "$free" ]] || die "Couldn't read free memory from memory_pressure."
            echo $(($(host_memory_mb) * free / 100))
            ;;
        linux) awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo ;;
    esac
}

# Free disk space where SANDBOX_HOME lives, in GB.
available_disk_gb() {
    local dir="$SANDBOX_HOME"
    while [[ ! -d "$dir" ]]; do dir="$(dirname "$dir")"; done
    df -Pk "$dir" | awk 'NR == 2 { print int($4 / 1048576) }'
}

# Prints one line per VM running on this host, sandbox's or not: QEMU processes and Tart VMs.
running_vms() {
    pgrep -fl 'qemu-system-' 2>/dev/null | sed 's/^[0-9]* /qemu: /' | cut -c1-120 || true
    if command -v tart >/dev/null; then
        tart list --source local --format json 2>/dev/null |
            python3 -I -c 'import json, sys; [print("tart:", v["Name"]) for v in json.load(sys.stdin) if v.get("State") == "running" or v.get("Running")]' ||
            true
    fi
}

# Prints what of Docker is running, if anything.
docker_running() {
    local process
    for process in com.docker.backend dockerd OrbStack colima; do
        if pgrep -x "$process" >/dev/null 2>&1; then
            echo "$process"
            return 0
        fi
    done
    return 1
}

# Refuses to start a VM that would starve the host: another VM already running on a small host,
# Docker running, too little free memory for the VM plus headroom, or too little disk.
#   check_host <memory MB> <disk GB the VM may grow by>
check_host() {
    local memory="$1" disk="$2" running count available free docker
    running="$(running_vms)"
    count="$(grep -c . <<<"$running" || true)"
    if ((count >= $(max_running))); then
        die "$(printf 'A VM is already running, and this host runs %s at a time (SANDBOX_MAX_RUNNING):\n%s\nStop it first: sandbox down' "$(max_running)" "$running")"
    fi
    if docker="$(docker_running)"; then
        die "Docker is running ($docker). Quit it first, from its menu or with: osascript -e 'quit app \"Docker\"' (Linux: sudo systemctl stop docker). Never run it alongside a VM."
    fi
    available="$(available_memory_mb)"
    if ((available < memory + reserve_memory_mb)); then
        die "Only $available MB of memory is free; the VM needs $memory MB plus $reserve_memory_mb MB for the host (SANDBOX_RESERVE_MEMORY_MB). Close something, or give the VM less with SANDBOX_MEMORY_MB."
    fi
    free="$(available_disk_gb)"
    if ((free < disk + reserve_disk_gb)); then
        die "Only $free GB of disk is free; this needs $disk GB plus $reserve_disk_gb GB for the host (SANDBOX_RESERVE_DISK_GB)."
    fi
}

ensure_key() {
    [[ -f "$ssh_key" ]] && return 0
    mkdir -p "$keys_dir"
    chmod 700 "$keys_dir"
    ssh-keygen -q -t ed25519 -N '' -C sandbox -f "$ssh_key"
}

# Deletes a folder sandbox made, with everything in it. It refuses any path outside
# SANDBOX_HOME's machines, bases, and temporary folders, so a bad variable can't reach anything else.
remove_tree() {
    local path="$1" real home
    [[ -d "$path" ]] || return 0
    real="$(cd "$path" && pwd -P)"
    home="$(cd "$SANDBOX_HOME" && pwd -P)"
    case "$real" in
        "$home"/machines/"$name_prefix"?* | "$home"/bases/*.partial.* | "$home"/bases/*.old.* | "$home"/tmp/?*) ;;
        *) die "Refusing to delete $real: sandbox deletes only folders it made under $home." ;;
    esac
    find "$real" -depth -delete
}

# A new empty folder under SANDBOX_HOME/tmp, for work that remove_tree cleans up.
make_temp_dir() {
    mkdir -p "$SANDBOX_HOME/tmp"
    mktemp -d "$SANDBOX_HOME/tmp/$1.XXXXXX"
}

# Machine names: sandbox-<os>-<four hex digits> unless given. A given name gets the prefix.
new_machine_name() {
    local os="$1" name="${2:-}"
    if [[ -z "$name" ]]; then
        name="$name_prefix$os-$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')"
    fi
    [[ "$name" == "$name_prefix"* ]] || name="$name_prefix$name"
    [[ "$name" =~ ^[a-z0-9-]+$ ]] || die "A machine name takes lower-case letters, digits, and dashes: $name"
    [[ "$name" != *-base ]] || die "Names ending in -base are for base VMs."
    echo "$name"
}

# The machines sandbox has made, one name per line.
machine_names() {
    local dir
    for dir in "$machines_dir"/"$name_prefix"*; do
        [[ -f "$dir/machine.env" ]] && basename "$dir"
    done
    return 0
}

# Reads a machine's settings into machine_* variables.
load_machine() {
    local name="$1" file="$machines_dir/$1/machine.env"
    [[ "$name" == "$name_prefix"* ]] || die "sandbox manages only machines named $name_prefix*, not $name."
    [[ -f "$file" ]] || die "There's no machine $name. sandbox status lists them."
    machine_name="$name"
    machine_dir="$machines_dir/$name"
    # shellcheck source=/dev/null
    source "$file"
}

# Picks the machine a command acts on: the one named, or the only one there is.
pick_machine() {
    local name="${1:-}" names count
    if [[ -n "$name" ]]; then
        [[ "$name" == "$name_prefix"* ]] || name="$name_prefix$name"
        load_machine "$name"
        return
    fi
    names="$(machine_names)"
    count="$(grep -c . <<<"$names" || true)"
    case "$count" in
        0) die "No machine is up. Start one: sandbox up <os>" ;;
        1) load_machine "$names" ;;
        *) die "$(printf 'Several machines are up; name one with --name:\n%s' "$names")" ;;
    esac
}

# Prints a free TCP port on 127.0.0.1, from the given one up.
free_port() {
    python3 -I - "$1" <<'PY'
import socket, sys

port = int(sys.argv[1])
while port < 65535:
    with socket.socket() as sock:
        try:
            sock.bind(("127.0.0.1", port))
        except OSError:
            port += 1
            continue
    print(port)
    break
PY
}
