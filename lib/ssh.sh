#!/usr/bin/env bash
# SSH and scp into a machine, after load_machine has set machine_host, machine_port,
# machine_user, and machine_dir. Each machine keeps its own known_hosts, so a copy that reuses
# an address never trips over another's host key, and nothing is written to ~/.ssh.

# Commands are meant to expand here, before they go to the machine.
# shellcheck disable=SC2029,SC2154

ssh_options() {
    printf '%s\n' \
        -i "$ssh_key" \
        -p "${1:-$machine_port}" \
        -o IdentitiesOnly=yes \
        -o BatchMode=yes \
        -o StrictHostKeyChecking=accept-new \
        -o "UserKnownHostsFile=$machine_dir/known_hosts" \
        -o ConnectTimeout=5 \
        -o ServerAliveInterval=15 \
        -o LogLevel=ERROR
}

# Runs a command on the machine as its user, or as the user given in SSH_USER.
machine_ssh() {
    local options=()
    while IFS= read -r line; do options+=("$line"); done < <(ssh_options)
    ssh "${options[@]}" "${SSH_USER:-$machine_user}@$machine_host" "$@"
}

# Copies with scp. A path that starts with `vm:` is on the machine, relative to the user's home
# folder unless absolute.
machine_copy() {
    local options=() args=() arg
    while IFS= read -r line; do
        # scp names the port with -P where ssh uses -p.
        [[ "$line" == -p ]] && line=-P
        options+=("$line")
    done < <(ssh_options)
    for arg in "$@"; do
        case "$arg" in
            vm:*) args+=("${SSH_USER:-$machine_user}@$machine_host:${arg#vm:}") ;;
            *) args+=("$arg") ;;
        esac
    done
    scp -q "${options[@]}" "${args[@]}"
}

# Waits until SSH answers, for at most the given number of seconds. A second argument names a
# function that says whether the VM is still running, so a VM that died fails at once.
wait_for_ssh() {
    local deadline=$((SECONDS + $1)) alive="${2:-true}"
    until machine_ssh 'exit 0' >/dev/null 2>&1; do
        "$alive" || die "The VM stopped before SSH answered."
        ((SECONDS < deadline)) || die "SSH didn't answer within $1 seconds."
        sleep 5
    done
}
