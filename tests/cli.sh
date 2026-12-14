#!/usr/bin/env bash
# Checks the command line and the guardrails without starting a VM, in a throwaway SANDBOX_HOME.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SANDBOX_HOME="$(mktemp -d "${TMPDIR:-/tmp}/sandbox-test.XXXXXX")"
export SANDBOX_HOME
failures=0

expect() {
    local description="$1" status="$2" text="$3"
    shift 3
    local said code
    said="$("$@" 2>&1)"
    code=$?
    if [[ "$code" != "$status" || "$said" != *"$text"* ]]; then
        echo "FAIL $description: exit $code, said: $said"
        failures=$((failures + 1))
    else
        echo "pass $description"
    fi
}

expect "help lists the commands" 0 "create <os>" bin/sandbox help
expect "an unknown command fails" 2 "Usage:" bin/sandbox frobnicate
expect "an unknown OS is refused" 1 "must be one of: macos windows ubuntu" bin/sandbox up plan9
expect "up needs a base" 1 "There's no ubuntu base yet" bin/sandbox up ubuntu
expect "down with nothing up says so" 1 "No machine is up" bin/sandbox down
expect "down --all with nothing up is fine" 0 "No machines are up" bin/sandbox down --all
expect "a machine without the prefix gets it" 1 "no machine sandbox-other" bin/sandbox ssh --name other
expect "status runs" 0 "Bases (" bin/sandbox status
expect "--sip is only for macOS" 1 "--sip is for macOS" bin/sandbox create ubuntu --sip off

# The library's guardrails, called directly.
lib() {
    bash -c "set -euo pipefail; root=\$PWD; source lib/common.sh; source lib/host.sh; $1"
}
expect "remove_tree refuses a folder it didn't make" 1 "Refusing to delete" lib 'mkdir -p "$SANDBOX_HOME/keep"; remove_tree "$SANDBOX_HOME/keep"'
expect "remove_tree refuses a path outside SANDBOX_HOME" 1 "Refusing to delete" lib 'remove_tree "$HOME"'
expect "remove_tree deletes a temporary folder" 0 "gone" lib 'dir="$(make_temp_dir test)"; touch "$dir/a"; remove_tree "$dir"; [[ ! -e "$dir" ]] && echo gone'
expect "machine names get the prefix" 0 "sandbox-mine" lib 'new_machine_name windows mine'
expect "machine names are random by default" 0 "sandbox-ubuntu-" lib 'new_machine_name ubuntu'
expect "a name ending in -base is refused" 1 "for base VMs" lib 'new_machine_name macos macos-base'
expect "the host check refuses past the running limit" 1 "already running" lib 'running_vms() { echo "qemu: other"; }; docker_running() { return 1; }; SANDBOX_MAX_RUNNING=1 check_host 1 1'
expect "the host check refuses with Docker running" 1 "Docker is running" lib 'running_vms() { :; }; docker_running() { echo dockerd; }; check_host 1 1'
expect "the host check refuses too little memory" 1 "of memory is free" lib 'running_vms() { :; }; docker_running() { return 1; }; available_memory_mb() { echo 2000; }; check_host 4096 1'
expect "the host check refuses too little disk" 1 "of disk is free" lib 'running_vms() { :; }; docker_running() { return 1; }; available_memory_mb() { echo 99999; }; available_disk_gb() { echo 5; }; check_host 1 1'
expect "an 8 GB host gives a VM 3 GB" 0 "3072" lib 'host_memory_mb() { echo 8192; }; vm_memory_mb windows'
expect "a 32 GB host gives Windows 6 GB" 0 "6144" lib 'host_memory_mb() { echo 32768; }; vm_memory_mb windows'
expect "a 32 GB host gives others 4 GB" 0 "4096" lib 'host_memory_mb() { echo 32768; }; vm_memory_mb ubuntu'
expect "macOS gets its 4 GB minimum on an 8 GB host" 0 "4096" lib 'host_memory_mb() { echo 8192; }; vm_memory_mb macos'
expect "a 6 GB host is refused" 1 "too little memory" lib 'host_memory_mb() { echo 6144; }; vm_memory_mb ubuntu'
expect "the host check passes with room" 0 "ok" lib 'running_vms() { :; }; docker_running() { return 1; }; available_memory_mb() { echo 99999; }; available_disk_gb() { echo 999; }; check_host 1 1 && echo ok'

find "$SANDBOX_HOME" -depth -delete
if ((failures > 0)); then
    echo "$failures failed"
    exit 1
fi
echo "cli: ok"
