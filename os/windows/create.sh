#!/usr/bin/env bash
# `sandbox create windows`: builds the Windows 11 base VM with no one at the screen, for the
# host's architecture (ARM64 on an Apple-silicon Mac, x64 on an x86-64 PC).
#
# It downloads Windows 11 Pro from Microsoft's Media Creation Tool catalog, the virtio drivers,
# and Win32-OpenSSH, into SANDBOX_HOME/cache/windows; builds a bootable setup ISO from the
# download and a config ISO holding the answer file; installs Windows into a new disk; lets the
# first-logon script set the machine up; logs the test user on once, so copies start with its
# profile made; and shuts down. About 20 minutes after 5.5 GB of downloads. Downloads and the
# setup ISO are reused by the next create.
#
#   SANDBOX_WINDOWS_ISO   A Windows 11 ISO of your own for this architecture, used instead of the
#                         catalog's download. Setup installs the image named "Windows 11 Pro".
# Needs qemu, xorriso, and, without SANDBOX_WINDOWS_ISO, wimlib.

# shellcheck disable=SC2154

windows_catalog_url="https://go.microsoft.com/fwlink/?LinkId=2156292"
windows_virtio_url="https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso"
windows_openssh_version="10.4.0.0p1-Preview"
windows_disk_size=64G
windows_first_logon_marker='C:\Windows\Temp\sandbox-setup.done'

# Sets the names that differ by architecture: Windows', the catalog's, the drivers' folder,
# and the OpenSSH download with its SHA-256.
windows_arch_names() {
    case "$guest_arch" in
        aarch64)
            windows_arch=arm64
            catalog_arch=ARM64
            driver_arch=ARM64
            openssh_zip=OpenSSH-ARM64.zip
            openssh_sha256=d2b1928225479fec9e0c938f527fdb5ed676446cca1bbcc5af84aca1f272842e
            ;;
        x86_64)
            windows_arch=amd64
            catalog_arch=x64
            driver_arch=amd64
            openssh_zip=OpenSSH-Win64.zip
            openssh_sha256=b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957
            ;;
    esac
}

# Downloads a file unless it's already there with the expected hash, then checks the hash.
#   fetch <url> <file> <1 or 256> <expected hash>
fetch() {
    local url="$1" file="$2" algorithm="$3" expected="$4"
    if [[ -f "$file" ]] && [[ "$(shasum -a "$algorithm" "$file" | cut -d' ' -f1)" == "$expected" ]]; then
        return
    fi
    log "Downloading $(basename "$file")"
    curl -fsSL --retry 3 -C - -o "$file" "$url" || curl -fsSL --retry 3 -o "$file" "$url"
    [[ "$(shasum -a "$algorithm" "$file" | cut -d' ' -f1)" == "$expected" ]] || die "Hash mismatch for $file."
}

# Prints the URL, SHA-1, and file name of the catalog's Windows 11 Pro en-US ESD for this
# architecture.
windows_find_esd() {
    local catalog="$1/catalog"
    mkdir -p "$catalog"
    curl -fsSL -o "$catalog/products.cab" "$windows_catalog_url"
    tar -xf "$catalog/products.cab" -C "$catalog" products.xml
    python3 -I - "$catalog/products.xml" "$catalog_arch" <<'PY'
import sys
import xml.etree.ElementTree as ET

for file in ET.parse(sys.argv[1]).iter("File"):
    fields = {child.tag: (child.text or "") for child in file}
    if (fields.get("Architecture"), fields.get("LanguageCode"), fields.get("Edition")) == (sys.argv[2], "en-us", "Professional"):
        print(fields["FilePath"], fields["Sha1"], fields["FileName"])
        break
else:
    sys.exit(f"No Windows 11 Pro {sys.argv[2]} en-US image in the catalog.")
PY
}

# Builds the setup ISO the way the Media Creation Tool does: image 1 of the ESD is the media
# itself, images 2 and 3 (Windows PE and Windows Setup) make boot.wim, and the Pro image makes
# install.esd. install.esd is over 4 GB; ISO level 3 stores it in several extents, which
# Windows Setup reads. Prints the ISO's path.
windows_setup_iso() {
    local cache="$1"
    if [[ -n "${SANDBOX_WINDOWS_ISO:-}" ]]; then
        [[ -f "$SANDBOX_WINDOWS_ISO" ]] || die "No ISO at $SANDBOX_WINDOWS_ISO (SANDBOX_WINDOWS_ISO)."
        echo "$SANDBOX_WINDOWS_ISO"
        return
    fi
    host_need wimlib-imagex wimlib wimtools wimlib-utils
    local esd_url esd_sha1 esd_name
    read -r esd_url esd_sha1 esd_name < <(windows_find_esd "$cache")
    local iso="$cache/${esd_name%.esd}.iso"
    if [[ -f "$iso" ]]; then
        echo "$iso"
        return
    fi
    fetch "$esd_url" "$cache/$esd_name" 1 "$esd_sha1"
    log "Building $(basename "$iso")"
    local media
    media="$(make_temp_dir windows-media)"
    wimlib-imagex apply "$cache/$esd_name" 1 "$media" >/dev/null
    wimlib-imagex export "$cache/$esd_name" 2 "$media/sources/boot.wim" --compress=LZX >/dev/null
    wimlib-imagex export "$cache/$esd_name" 3 "$media/sources/boot.wim" --boot >/dev/null
    wimlib-imagex export "$cache/$esd_name" "Windows 11 Pro" "$media/sources/install.esd" --compress=LZMS --solid >/dev/null
    # The no-prompt boot image skips "Press any key to boot from CD or DVD".
    xorriso -as mkisofs -quiet \
        -iso-level 3 -J -joliet-long -D -N -relaxed-filenames -allow-lowercase \
        -V WIN11_SETUP \
        -e efi/microsoft/boot/efisys_noprompt.bin -no-emul-boot \
        -o "$iso.partial" "$media" >&2
    mv "$iso.partial" "$iso"
    chmod -R u+w "$media"
    remove_tree "$media"
    # The ESD is in the ISO now.
    rm -f "$cache/$esd_name"
    echo "$iso"
}

# Builds the small ISO holding the answer file, the first-logon script, OpenSSH, sandbox's
# public key, the virtio storage and network drivers that Setup loads from $WinPEDriver$, and
# on ARM the display driver the first-logon script installs.
windows_config_iso() {
    local cache="$1" iso="$2" config driver
    fetch "https://github.com/PowerShell/Win32-OpenSSH/releases/download/$windows_openssh_version/$openssh_zip" \
        "$cache/$openssh_zip" 256 "$openssh_sha256"
    # Fedora publishes no checksum next to the stable ISO, so it's only checked to open.
    if [[ ! -f "$cache/virtio-win.iso" ]]; then
        log "Downloading virtio-win.iso"
        curl -fsSL --retry 3 -o "$cache/virtio-win.iso.partial" "$windows_virtio_url"
        mv "$cache/virtio-win.iso.partial" "$cache/virtio-win.iso"
    fi
    xorriso -indev "$cache/virtio-win.iso" -ls "/NetKVM/w11/$driver_arch" >/dev/null 2>&1 ||
        die "virtio-win.iso has no $driver_arch network driver."

    config="$(make_temp_dir windows-config)"
    mkdir -p "$config/\$WinPEDriver\$"
    sed "s/@ARCH@/$windows_arch/g" "$root/os/windows/autounattend.xml" >"$config/autounattend.xml"
    cp "$root/os/windows/first-logon.ps1" "$cache/$openssh_zip" "$config/"
    cp "$ssh_key.pub" "$config/authorized_keys"
    for driver in viostor vioscsi NetKVM; do
        xorriso -osirrox on -indev "$cache/virtio-win.iso" -extract "/$driver/w11/$driver_arch" "$config/\$WinPEDriver\$/$driver" >/dev/null 2>&1
    done
    if [[ "$guest_arch" == aarch64 ]]; then
        xorriso -osirrox on -indev "$cache/virtio-win.iso" -extract "/viogpudo/w11/$driver_arch" "$config/viogpudo" >/dev/null 2>&1
    fi
    chmod -R u+w "$config"
    make_iso SANDBOX_CONFIG "$iso" "$config"
    remove_tree "$config"
}

create_windows() {
    windows_arch_names
    qemu_resolve
    host_need xorriso xorriso xorriso xorriso
    host_need curl curl curl curl
    local memory
    memory="$(vm_memory_mb windows)"
    check_host "$memory" 30

    local cache="$cache_dir/windows" setup_iso partial
    mkdir -p "$cache"
    setup_iso="$(windows_setup_iso "$cache")"
    partial="$(mktemp -d "$bases_dir/windows.partial.XXXXXX")"
    windows_config_iso "$cache" "$partial/config.iso"

    log "Creating a $windows_disk_size disk and fresh firmware variables"
    qemu-img create -q -f qcow2 "$partial/disk.qcow2" "$windows_disk_size"
    cp "$efi_vars_template" "$partial/efi-vars.fd"

    # create's own VM, reached the way copies are.
    machine_name="$(basename "$partial")"
    machine_dir="$partial"
    machine_kind=qemu
    machine_os=windows
    machine_host=127.0.0.1
    machine_user=admin
    machine_port="$(free_port 2201)"
    local vnc cdroms=()
    vnc="$(free_vnc_display)"
    local fail_hint="VNC while it runs: 127.0.0.1:$((5900 + vnc)). The half-built VM is in $partial; stop it with kill \$(cat $partial/qemu.pid), and the next create deletes it."

    # Windows PE copies Windows to the disk, then restarts. -no-reboot turns that restart into
    # an exit, so the setup ISO can be detached before it boots again and starts over. Until
    # the first-logon script installs the virtio display driver, Windows on ARM draws only to ramfb.
    local first_display=
    [[ "$guest_arch" == aarch64 ]] && first_display=ramfb
    while IFS= read -r line; do cdroms+=("$line"); done < <(usb_cdrom_args setup "$setup_iso"; usb_cdrom_args config "$partial/config.iso")
    log "Installing Windows, first stage (Windows PE). $fail_hint"
    qemu_start "$partial" windows "$partial/disk.qcow2" "$partial/efi-vars.fd" "$machine_port" "$vnc" "$memory" "$first_display" -- "${cdroms[@]}" -no-reboot
    qemu_wait_exit "$partial" 5400 || {
        qemu_screenshot "$partial" "$partial/failure.png" 2>/dev/null || true
        die "Windows PE didn't finish within 90 minutes. Screenshot: $partial/failure.png. $fail_hint"
    }
    local written
    written="$(qemu-img info --output=json "$partial/disk.qcow2" | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["actual-size"])')"
    ((written > 4000000000)) || die "The first stage stopped before Windows was copied to the disk. $fail_hint"

    cdroms=()
    while IFS= read -r line; do cdroms+=("$line"); done < <(usb_cdrom_args config "$partial/config.iso")
    log "Installing Windows, second stage: devices, first logon, OpenSSH"
    qemu_start "$partial" windows "$partial/disk.qcow2" "$partial/efi-vars.fd" "$machine_port" "$vnc" "$memory" "$first_display" -- "${cdroms[@]}"
    alive_check() { qemu_running "$partial"; }
    wait_for_ssh 3600 alive_check
    local deadline=$((SECONDS + 900))
    until machine_ssh "Test-Path $windows_first_logon_marker" 2>/dev/null | grep -q True; do
        if ((SECONDS >= deadline)); then
            qemu_screenshot "$partial" "$partial/failure.png" 2>/dev/null || true
            die "The first-logon script didn't finish. Its log is C:\\Windows\\Temp\\sandbox-setup.log in the VM. $fail_hint"
        fi
        sleep 10
    done

    log "Restarting, to log the test user on once and make its profile"
    machine_ssh 'Stop-Computer -Force' >/dev/null 2>&1 || true
    qemu_wait_exit "$partial" 300 || qmp "$partial" '{"execute": "quit"}' >/dev/null
    qemu_start "$partial" windows "$partial/disk.qcow2" "$partial/efi-vars.fd" "$machine_port" "$vnc" "$memory"
    machine_user=tester
    wait_for_ssh 900 alive_check
    wait_for_desktop 900
    # The first logon keeps working for a while after the desktop shows.
    sleep 90
    machine_ssh '$v = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion"; "$($v.ProductName) $($v.DisplayVersion), build $($v.CurrentBuild), $env:PROCESSOR_ARCHITECTURE"' >&2 || true
    qemu_screenshot "$partial" "$partial/first-logon.png" 2>/dev/null || true

    log "Shutting down"
    SSH_USER=admin machine_ssh 'Stop-Computer -Force' >/dev/null 2>&1 || true
    qemu_wait_exit "$partial" 300 || qemu_stop "$partial"

    rm -f "$partial/config.iso" "$partial/qemu.pid" "$partial/qmp.sock" "$partial/known_hosts"
    {
        printf 'base_user=tester\n'
        printf 'base_users=%q\n' "tester (standard, logged on to the desktop), admin (administrator)"
        printf 'base_arch=%q\n' "$guest_arch"
        printf 'base_created=%q\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'base_source=%q\n' "$(basename "$setup_iso")"
    } >"$partial/base.env"
    install_base windows "$partial"
}

# Logs another user on to the desktop of a running copy, by changing the automatic logon and
# restarting. The user's password is its name.
windows_switch_desktop_user() {
    local new_user="$1" winlogon='HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    require_one_of "$new_user" "--user" tester admin
    log "Logging $new_user on to the desktop, and restarting"
    SSH_USER=admin machine_ssh "Set-ItemProperty -Path '$winlogon' -Name DefaultUserName -Value $new_user; Set-ItemProperty -Path '$winlogon' -Name DefaultPassword -Value $new_user; shutdown.exe /r /t 0" >/dev/null
    local deadline=$((SECONDS + 120))
    while machine_ssh 'exit 0' >/dev/null 2>&1; do
        ((SECONDS < deadline)) || die "The copy didn't restart."
        sleep 2
    done
    wait_for_ssh 600 machine_alive
}
