#!/usr/bin/env bash
# `sandbox create ubuntu`: builds the Ubuntu desktop base VM, for the host's architecture
# (arm64 or amd64). It downloads the Ubuntu cloud image into SANDBOX_HOME/cache/ubuntu, checks
# it against the published checksum, makes a 40 GB disk from it, and boots it once with a
# cloud-init seed (user-data.yaml) that installs the GNOME desktop, logs `tester` on at boot,
# and powers off. About half an hour, most of it downloads.
#
# It starts from the cloud image and cloud-init, which autoinstall is built on, rather than the
# desktop installer, so no installer image has to be repacked and the download is a tenth the size.
#
#   SANDBOX_UBUNTU_RELEASE   The release, 26.04 by default.

# shellcheck disable=SC2154

create_ubuntu() {
    qemu_resolve
    host_need curl curl curl curl
    local ubuntu_arch release image_name image_url cache partial seed_dir memory expected actual
    case "$guest_arch" in
        aarch64) ubuntu_arch=arm64 ;;
        x86_64) ubuntu_arch=amd64 ;;
    esac
    memory="$(vm_memory_mb ubuntu)"
    check_host "$memory" 20
    release="${SANDBOX_UBUNTU_RELEASE:-26.04}"
    image_name="ubuntu-$release-server-cloudimg-$ubuntu_arch.img"
    image_url="https://cloud-images.ubuntu.com/releases/$release/release"
    cache="$cache_dir/ubuntu"
    mkdir -p "$cache"

    expected="$(curl -fsSL "$image_url/SHA256SUMS" | awk -v name="*$image_name" '$2 == name { print $1 }')"
    [[ -n "$expected" ]] || die "Ubuntu $release publishes no $image_name."
    if [[ ! -f "$cache/$image_name" ]] || [[ "$(sha256_of "$cache/$image_name")" != "$expected" ]]; then
        log "Downloading $image_name"
        curl -fsSL --retry 3 -o "$cache/$image_name.partial" "$image_url/$image_name"
        mv "$cache/$image_name.partial" "$cache/$image_name"
    fi
    actual="$(sha256_of "$cache/$image_name")"
    [[ "$actual" == "$expected" ]] || die "The checksum of $image_name doesn't match the published one."

    partial="$(mktemp -d "$bases_dir/ubuntu.partial.XXXXXX")"
    qemu-img convert -O qcow2 "$cache/$image_name" "$partial/disk.qcow2"
    qemu-img resize -q "$partial/disk.qcow2" 40G
    cp "$efi_vars_template" "$partial/efi-vars.fd"

    seed_dir="$(make_temp_dir ubuntu-seed)"
    sed "s|@SSH_PUBLIC_KEY@|$(cat "$ssh_key.pub")|" "$root/os/ubuntu/user-data.yaml" >"$seed_dir/user-data"
    printf 'instance-id: sandbox-ubuntu\nlocal-hostname: sandbox-ubuntu\n' >"$seed_dir/meta-data"
    make_iso cidata "$partial/seed.iso" "$seed_dir"
    remove_tree "$seed_dir"

    local port vnc
    port="$(free_port 2201)"
    vnc="$(free_vnc_display)"
    log "Setting up Ubuntu $release; the serial console goes to $partial/serial.log, VNC 127.0.0.1:$((5900 + vnc))"
    qemu_start "$partial" ubuntu "$partial/disk.qcow2" "$partial/efi-vars.fd" "$port" "$vnc" "$memory" "" -- \
        -drive "if=virtio,format=raw,readonly=on,file=$partial/seed.iso" \
        -serial "file:$partial/serial.log"
    qemu_wait_exit "$partial" 5400 || die "Setup didn't finish within 90 minutes. See $partial/serial.log. Stop it with kill \$(cat $partial/qemu.pid); the next create deletes it."
    grep -q 'sandbox base set up' "$partial/serial.log" || log "The serial log doesn't show setup's last message; check $partial/serial.log."

    rm -f "$partial/seed.iso" "$partial/qemu.pid" "$partial/qmp.sock"
    {
        printf 'base_user=tester\n'
        printf 'base_users=%q\n' "tester (sudo without a password, logged on to GNOME)"
        printf 'base_arch=%q\n' "$guest_arch"
        printf 'base_created=%q\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'base_source=%q\n' "$image_name"
    } >"$partial/base.env"
    install_base ubuntu "$partial"
}
