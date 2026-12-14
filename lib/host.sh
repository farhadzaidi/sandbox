#!/usr/bin/env bash
# What depends on the host, decided in one place: its OS and architecture, and for QEMU the
# emulator, accelerator, machine, CPU, screen, network card, and UEFI firmware. Sourcing it
# only reads uname; qemu_resolve does the rest when a QEMU VM is about to start.
#
#   SANDBOX_EFI_CODE, SANDBOX_EFI_VARS   UEFI firmware and its variables template, both or neither.

# The variables set here are for the files that source this one.
# shellcheck disable=SC2034

case "$(uname -s)" in
    Darwin) host_os=macos ;;
    Linux) host_os=linux ;;
    *) host_os="$(uname -s)" ;;
esac
case "$(uname -m)" in
    arm64 | aarch64) host_arch=aarch64 ;;
    x86_64 | amd64) host_arch=x86_64 ;;
    *) host_arch="$(uname -m)" ;;
esac
# A guest of the host's own architecture runs on the hypervisor at full speed; any other would be
# emulated, far too slowly to test on, so guests always match the host.
guest_arch="$host_arch"

# Ends the script when a command is missing, naming the package that has it on this host.
#   host_need <command> <Homebrew package> <apt package> <dnf package>
host_need() {
    command -v "$1" >/dev/null && return 0
    if [[ "$host_os" == macos ]]; then
        die "$1 is missing. Install it with: brew install $2"
    fi
    die "$1 is missing. Install it with: sudo apt install $3 (Debian, Ubuntu), or sudo dnf install $4 (Fedora)"
}

# Which OS guests this host can run.
host_supports() {
    case "$1/$host_os/$host_arch" in
        macos/macos/aarch64) return 0 ;;
        macos/*) die "macOS guests run in Tart, which needs an Apple-silicon Mac. This host is $host_os on $host_arch." ;;
        windows/macos/aarch64 | ubuntu/macos/aarch64) return 0 ;;
        windows/linux/x86_64 | ubuntu/linux/x86_64 | windows/linux/aarch64 | ubuntu/linux/aarch64) return 0 ;;
        *) die "sandbox runs $1 guests on an Apple-silicon Mac or a Linux PC, not on $host_os on $host_arch." ;;
    esac
}

brew_qemu_share() {
    local prefix
    if prefix="$(brew --prefix qemu 2>/dev/null)"; then
        echo "$prefix/share/qemu"
    else
        echo /opt/homebrew/share/qemu
    fi
}

# Firmware pairs to try, one per line: the code, then its variables template. Windows installs
# with Setup's TPM and Secure Boot checks skipped, so firmware without Secure Boot is enough.
efi_candidates() {
    local brew=
    [[ "$host_os" == macos ]] && brew="$(brew_qemu_share)"
    case "$guest_arch" in
        aarch64)
            [[ -n "$brew" ]] && echo "$brew/edk2-aarch64-code.fd $brew/edk2-arm-vars.fd"
            echo "/usr/share/AAVMF/AAVMF_CODE.fd /usr/share/AAVMF/AAVMF_VARS.fd"
            echo "/usr/share/edk2/aarch64/QEMU_EFI-pflash.raw /usr/share/edk2/aarch64/vars-template-pflash.raw"
            echo "/usr/share/qemu/edk2-aarch64-code.fd /usr/share/qemu/edk2-arm-vars.fd"
            ;;
        x86_64)
            [[ -n "$brew" ]] && echo "$brew/edk2-x86_64-code.fd $brew/edk2-i386-vars.fd"
            echo "/usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_VARS_4M.fd"
            echo "/usr/share/OVMF/OVMF_CODE.fd /usr/share/OVMF/OVMF_VARS.fd"
            echo "/usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_VARS.fd"
            echo "/usr/share/edk2/x64/OVMF_CODE.4m.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd"
            echo "/usr/share/qemu/edk2-x86_64-code.fd /usr/share/qemu/edk2-i386-vars.fd"
            ;;
    esac
}

find_efi() {
    if [[ -n "${SANDBOX_EFI_CODE:-}${SANDBOX_EFI_VARS:-}" ]]; then
        efi_code="${SANDBOX_EFI_CODE:?SANDBOX_EFI_VARS is set, so SANDBOX_EFI_CODE must be too}"
        efi_vars_template="${SANDBOX_EFI_VARS:?SANDBOX_EFI_CODE is set, so SANDBOX_EFI_VARS must be too}"
        [[ -f "$efi_code" && -f "$efi_vars_template" ]] || die "No UEFI firmware at $efi_code and $efi_vars_template."
        return 0
    fi
    local code vars
    while read -r code vars; do
        if [[ -f "$code" && -f "$vars" ]]; then
            efi_code="$code"
            efi_vars_template="$vars"
            return 0
        fi
    done < <(efi_candidates)
    case "$host_os/$guest_arch" in
        macos/*) die "No UEFI firmware for $guest_arch. Install it with: brew install qemu" ;;
        */x86_64) die "No UEFI firmware for x86_64. Install it with: sudo apt install ovmf, or sudo dnf install edk2-ovmf. Or name it with SANDBOX_EFI_CODE and SANDBOX_EFI_VARS." ;;
        *) die "No UEFI firmware for aarch64. Install it with: sudo apt install qemu-efi-aarch64, or sudo dnf install edk2-aarch64." ;;
    esac
}

find_accel() {
    case "$host_os" in
        macos)
            [[ "$(sysctl -n kern.hv_support 2>/dev/null)" == 1 ]] ||
                die "This Mac doesn't offer the Hypervisor framework, which the VMs run on."
            qemu_accel=hvf
            ;;
        linux)
            if [[ -r /dev/kvm && -w /dev/kvm ]]; then
                qemu_accel=kvm
            elif [[ -e /dev/kvm ]]; then
                die "You can't open /dev/kvm. Join its group (sudo usermod -aG kvm \"\$USER\"), then log in again."
            else
                die "KVM isn't available: /dev/kvm doesn't exist. Turn on hardware virtualization (SVM on AMD, VT-x on Intel) in the firmware settings and reboot."
            fi
            ;;
    esac
}

# Works out how this host runs a QEMU VM, once, and sets qemu_binary, qemu_accel,
# qemu_machine, qemu_cpu, qemu_nic, efi_code, and efi_vars_template.
qemu_resolve() {
    [[ -n "${qemu_binary:-}" ]] && return 0
    case "$guest_arch" in
        aarch64)
            host_need qemu-system-aarch64 qemu qemu-system-arm qemu-system-aarch64
            qemu_machine=virt,highmem=on,gic-version=3
            ;;
        x86_64)
            host_need qemu-system-x86_64 qemu qemu-system-x86 qemu-system-x86
            qemu_machine=q35
            ;;
    esac
    host_need qemu-img qemu qemu-utils qemu-img
    find_accel
    find_efi
    qemu_cpu=host
    qemu_binary="qemu-system-$guest_arch"
}

# Writes an ISO 9660 image with Joliet and Rock Ridge names, labeled, of a folder's contents.
#   make_iso <label> <file.iso> <folder>
make_iso() {
    rm -f "$2"
    if command -v xorriso >/dev/null; then
        xorriso -as mkisofs -quiet -J -joliet-long -r -V "$1" -o "$2" "$3"
    elif [[ "$host_os" == macos ]]; then
        hdiutil makehybrid -quiet -iso -joliet -default-volume-name "$1" -o "$2" "$3"
    elif command -v genisoimage >/dev/null; then
        genisoimage -quiet -J -r -V "$1" -o "$2" "$3"
    else
        host_need xorriso xorriso xorriso xorriso
    fi
}

sha256_of() {
    if command -v sha256sum >/dev/null; then
        sha256sum "$1" | awk '{ print $1 }'
    else
        shasum -a 256 "$1" | awk '{ print $1 }'
    fi
}
