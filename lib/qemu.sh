#!/usr/bin/env bash
# Running a QEMU VM headless: no window, VNC on 127.0.0.1 only, QMP on a socket for screenshots
# and shutdown, and SSH forwarded from 127.0.0.1. A VM's pid file, QMP socket, and log live in
# its folder.

# shellcheck disable=SC2154

# Prints the QEMU arguments for the screen. Windows on ARM draws only to ramfb until its virtio
# display driver is installed, so its install passes `ramfb`.
qemu_display_args() {
    local os="$1" display="${2:-}"
    if [[ "$display" == ramfb ]]; then
        printf '%s\n' -device ramfb
        return
    fi
    case "$guest_arch" in
        # The guest's driver takes the screen size from the device.
        aarch64) printf '%s\n' -device "virtio-gpu-pci,xres=${SANDBOX_SCREEN_WIDTH:-1920},yres=${SANDBOX_SCREEN_HEIGHT:-1080}" ;;
        x86_64) printf '%s\n' -vga std ;;
    esac
}

# Starts a VM in the background and returns once QEMU has daemonized.
#   qemu_start <folder> <os> <disk> <efi vars> <ssh port> <vnc display> <memory MB> [display] [-- extra args]
qemu_start() {
    local dir="$1" os="$2" disk="$3" vars="$4" port="$5" vnc="$6" memory="$7" display="${8:-}"
    shift 8 || shift $#
    [[ "${1:-}" == -- ]] && shift
    qemu_resolve
    local nic=virtio-net-pci disk_args=() display_args=()
    case "$os" in
        windows)
            # NVMe needs no driver in Windows. On x86-64, Windows has a driver for this Intel card.
            disk_args=(-drive "if=none,id=disk0,format=qcow2,discard=unmap,file=$disk" -device nvme,drive=disk0,serial=sandbox-disk0)
            [[ "$guest_arch" == x86_64 ]] && nic=e1000e
            ;;
        ubuntu)
            disk_args=(-drive "if=virtio,format=qcow2,discard=unmap,file=$disk")
            ;;
    esac
    while IFS= read -r line; do display_args+=("$line"); done < <(qemu_display_args "$os" "$display")
    local cpu="$qemu_cpu"
    if [[ "$os" == windows && "$qemu_accel" == kvm ]]; then
        # Hyper-V enlightenments make Windows' timers and spinlocks cheap under KVM.
        cpu+=,hv_relaxed,hv_vapic,hv_spinlocks=0x1fff,hv_time
    fi
    rm -f "$dir/qmp.sock"
    "$qemu_binary" \
        -name "$(basename "$dir")" \
        -machine "$qemu_machine" \
        -accel "$qemu_accel" \
        -cpu "$cpu" \
        -smp "$(vm_cpus)" \
        -m "${memory}M" \
        -drive "if=pflash,format=raw,readonly=on,file=$efi_code" \
        -drive "if=pflash,format=raw,file=$vars" \
        "${disk_args[@]}" \
        -device qemu-xhci,id=xhci,p2=8,p3=8 \
        -device usb-kbd,bus=xhci.0 \
        -device usb-tablet,bus=xhci.0 \
        "${display_args[@]}" \
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$port-:22" \
        -device "$nic,netdev=net0" \
        -display none \
        -vnc "127.0.0.1:$vnc" \
        -qmp "unix:$dir/qmp.sock,server=on,wait=off" \
        -pidfile "$dir/qemu.pid" \
        -daemonize \
        -D "$dir/qemu.log" \
        "$@"
}

# Arguments that attach an ISO as a USB CD-ROM, which Windows and UEFI read without drivers.
usb_cdrom_args() {
    printf '%s\n' \
        -drive "if=none,id=$1,media=cdrom,readonly=on,file=$2" \
        -device "usb-storage,bus=xhci.0,drive=$1,removable=on"
}

qemu_running() {
    local dir="$1"
    [[ -f "$dir/qemu.pid" ]] && kill -0 "$(cat "$dir/qemu.pid")" 2>/dev/null
}

# Sends one QMP command, given as JSON, and prints the reply.
qmp() {
    python3 -I - "$1/qmp.sock" "$2" <<'PY'
import json, socket, sys

sock = socket.socket(socket.AF_UNIX)
sock.connect(sys.argv[1])
stream = sock.makefile("rw")
stream.readline()
for command in ('{"execute": "qmp_capabilities"}', sys.argv[2]):
    stream.write(command + "\n")
    stream.flush()
    while True:
        reply = json.loads(stream.readline())
        if "event" not in reply:
            break
print(json.dumps(reply))
PY
}

# Saves the VM's screen as a PNG.
qemu_screenshot() {
    local dir="$1" file="$2"
    qmp "$dir" "{\"execute\": \"screendump\", \"arguments\": {\"filename\": \"$file\", \"format\": \"png\"}}" >/dev/null
}

# Waits until QEMU exits, for at most the given number of seconds.
qemu_wait_exit() {
    local dir="$1" deadline=$((SECONDS + $2))
    while qemu_running "$dir"; do
        ((SECONDS < deadline)) || return 1
        sleep 2
    done
}

# Shuts the VM down through ACPI, or powers it off when it doesn't stop within two minutes.
qemu_stop() {
    local dir="$1"
    qemu_running "$dir" || return 0
    qmp "$dir" '{"execute": "system_powerdown"}' >/dev/null 2>&1 || true
    if ! qemu_wait_exit "$dir" 120; then
        log "It didn't shut down within two minutes; powering it off."
        qmp "$dir" '{"execute": "quit"}' >/dev/null 2>&1 || kill "$(cat "$dir/qemu.pid")" 2>/dev/null || true
        qemu_wait_exit "$dir" 30 || die "QEMU didn't exit. Its pid is in $dir/qemu.pid."
    fi
}

# Prints a free VNC display number, from 20 up.
free_vnc_display() {
    local port
    port="$(free_port 5920)"
    echo $((port - 5900))
}
