#!/usr/bin/env bash
# `sandbox create macos [--sip off]`: builds the macOS base VM in Tart, `sandbox-macos-base`.
#
# It clones the Cirrus Labs base image (user admin, password admin, logged on to the desktop at
# boot, sudo without a password), puts sandbox's SSH key in, runs guest-setup.sh inside (no
# sleep, no screen saver, no automatic updates), and shuts down. The image downloads once into
# Tart's cache, about 25 GB.
#
# --sip off also turns System Integrity Protection off, unattended: it boots macOS Recovery and
# types `csrutil disable` into its Terminal over VNC. With SIP off a test can grant privacy
# permissions such as Accessibility by writing the TCC database; with it on, nothing can.
#
#   SANDBOX_MACOS_IMAGE   The image to clone. macOS 15, pinned by digest, by default, so every
#                         base has the same macOS and the same machine identity.

# shellcheck disable=SC2154

macos_default_image=ghcr.io/cirruslabs/macos-sequoia-base@sha256:8386ef670c04b38e57bd0e97fe2cde6bc0598e1bcfba0212ecba1814e659a6b1

# Turns SIP off in a stopped VM: boots it into Recovery with a VNC server, picks Options, opens
# Terminal, runs csrutil, and halts. Screenshots of each step go to the given folder.
macos_disable_sip() {
    local vm="$1" dir="$2" url deadline vnc=(python3 -I "$root/lib/vnc.py")
    log "Turning System Integrity Protection off, in macOS Recovery"
    # With --no-graphics (and CI set, for older Tart) Tart prints the VNC address instead of opening
    # Screen Sharing on the host's desktop.
    CI=1 tart_start "$vm" "$dir/recovery.log" --recovery --vnc-experimental
    deadline=$((SECONDS + 120))
    until url="$(grep -o 'vnc://[^ ]*' "$dir/recovery.log" | head -n 1 | sed 's/\.\.\.$//')" && [[ -n "$url" ]]; do
        ((SECONDS < deadline)) || die "Tart printed no VNC address. See $dir/recovery.log."
        sleep 2
    done
    # Recovery shows the startup options: the disk, then Options; Return picks Options and opens
    # the Recovery window. Apple's VNC server drops keyboard shortcuts, so Terminal is opened
    # from the Utilities menu with clicks, in the screen's pixels for a 1920x1080 display at 2x
    # (create sets that display). csrutil asks for admin's password, then halt powers off.
    "${vnc[@]}" "$url" wait:60 shot:"$dir/sip-1-startup.png" key:Right wait:1 key:Right wait:1 key:Return \
        wait:45 shot:"$dir/sip-2-recovery.png" click:486,22 wait:3 click:493,128 \
        wait:10 shot:"$dir/sip-3-terminal.png" text:"csrutil disable" key:Return \
        wait:6 text:admin key:Return \
        wait:8 shot:"$dir/sip-4-disabled.png" text:"halt" key:Return
    deadline=$((SECONDS + 120))
    while tart_running "$vm"; do
        ((SECONDS < deadline)) || {
            tart stop "$vm" >/dev/null
            die "Recovery didn't halt; SIP may not be off. Screenshots: $dir/sip-*.png"
        }
        sleep 3
    done
}

# Puts sandbox's key in the admin user's authorized_keys: through Tart's guest agent when the
# image has it, else over SSH with the image's password, typed by expect.
macos_authorize_key() {
    local vm="$1" key
    key="$(cat "$ssh_key.pub")"
    if tart exec -i "$vm" /bin/sh -c 'mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys' <"$ssh_key.pub" 2>/dev/null; then
        return 0
    fi
    host_need expect expect expect expect
    MACHINE_KEY="$key" KNOWN_HOSTS="$machine_dir/known_hosts" HOST="$machine_host" expect -f - <<'EXPECT' >/dev/null
set timeout 60
spawn ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$env(KNOWN_HOSTS) -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive admin@$env(HOST) "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '$env(MACHINE_KEY)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
expect {
    -re "assword" { send "admin\r"; exp_continue }
    eof
}
EXPECT
}

create_macos() {
    local sip="$1" image="${SANDBOX_MACOS_IMAGE:-$macos_default_image}" build partial memory disk=10
    need_tart
    memory="$(vm_memory_mb macos)"
    # A first create downloads the image into Tart's cache.
    tart list --source oci --format json | python3 -I -c 'import json, sys; sys.exit(not any(v["Name"] == sys.argv[1] for v in json.load(sys.stdin)))' "$image" ||
        disk=60
    check_host "$memory" "$disk"

    partial="$(mktemp -d "$bases_dir/macos.partial.XXXXXX")"
    build="${name_prefix}macos-build-$(basename "$partial" | sed 's/.*\.//' | tr '[:upper:]' '[:lower:]')"
    machine_name="$build"
    machine_dir="$partial"
    machine_kind=tart
    machine_os=macos
    machine_user=admin
    machine_port=22

    log "Cloning $image to $build"
    tart clone "$image" "$build"
    tart set "$build" --cpu "$(vm_cpus)" --memory "$memory" --display 1920x1080
    if [[ "$sip" == off ]]; then
        macos_disable_sip "$build" "$partial"
    fi

    tart_start "$build" "$partial/tart.log"
    machine_host="$(tart ip --wait 180 "$build")" || die "The VM got no address. See $partial/tart.log."
    alive_check() { tart_running "$build"; }
    # sshd answers a little after the address appears.
    local deadline=$((SECONDS + 300))
    until nc -z -G 5 "$machine_host" 22 2>/dev/null; do
        ((SECONDS < deadline)) || die "SSH didn't open on $machine_host."
        sleep 5
    done
    macos_authorize_key "$build"
    wait_for_ssh 300 alive_check
    machine_copy "$root/os/macos/guest-setup.sh" vm:guest-setup.sh
    machine_ssh 'bash guest-setup.sh && rm guest-setup.sh'
    local status
    status="$(machine_ssh 'csrutil status')"
    log "$status"
    if [[ "$sip" == off && "$status" != *disabled* ]]; then
        die "SIP is still on. Screenshots of the attempt: $partial/sip-*.png. The next create deletes the half-built VM, $build."
    fi
    machine_ssh 'sw_vers' >&2
    tart_shutdown "$build"

    if tart_exists "$macos_base"; then
        log "Replacing the old base"
        tart delete "$macos_base"
    fi
    tart rename "$build" "$macos_base"
    rm -f "$partial/known_hosts"
    {
        printf 'base_user=admin\n'
        printf 'base_users=%q\n' "admin (administrator, sudo without a password, logged on to the desktop)"
        printf 'base_arch=aarch64\n'
        printf 'base_sip=%q\n' "$sip"
        printf 'base_created=%q\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'base_source=%q\n' "$image"
    } >"$partial/base.env"
    if [[ -d "$(base_dir macos)" ]]; then
        local old
        old="$(base_dir macos).old.$$"
        mv "$(base_dir macos)" "$old"
        remove_tree "$old"
    fi
    mv "$partial" "$(base_dir macos)"
    log "The macos base is ready: Tart VM $macos_base"
}
