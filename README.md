# sandbox

Clean, throwaway test machines for macOS, Windows, and Ubuntu, and a guide for coding agents
that test software on them.

[Commands](#commands) · [Settings](#settings) · [The guide](skill/test-machines/SKILL.md) · [Hosts](#hosts)

## What it is

Two parts, usable on their own:

- **VM tooling.** `sandbox create <os>` builds a clean base VM once, unattended. `sandbox up <os>`
  starts a throwaway copy of it and prints how to reach it; `sandbox down` deletes the copy.
  Nothing a test does survives the run.
- **A skill for coding agents** ([`skill/test-machines`](skill/test-machines/SKILL.md)): when
  to test on a machine (an OS check after a major change, a release check of every install
  method before each release), how to keep the owner's machine and accounts out of it, and the
  lessons per OS. It works with any agent that reads `SKILL.md` skills; others can be pointed at
  the file.

## Get started

```sh
git clone <this repository> ~/src/sandbox
ln -s ~/src/sandbox/bin/sandbox ~/.local/bin/sandbox
ln -s ~/src/sandbox/skill/test-machines ~/.claude/skills/test-machines   # or your agent's skills folder

sandbox create windows                 # once: about 20 minutes after 5.5 GB of downloads
eval "$(sandbox up windows)"           # a fresh copy; exports TEST_MACHINE_*
ssh -i "$TEST_MACHINE_KEY" -p "$TEST_MACHINE_PORT" "$TEST_MACHINE_USER@$TEST_MACHINE_HOST" whoami
sandbox down                           # stop it and delete it
```

## Commands

| Command | Does |
| --- | --- |
| `create <os> [--replace] [--sip off]` | Builds the base VM for an OS, unattended. `--sip off` turns System Integrity Protection off in the macOS base. |
| `up <os> [--name N] [--user U]` | Starts a throwaway copy of the base and waits for SSH and the desktop. Prints the settings below as shell exports. `--user admin` logs the Windows administrator on to the desktop instead of the standard user. |
| `down [--name N \| --all]` | Stops a copy and deletes it, and checks nothing of it is left. |
| `ssh [--name N] [--user U] [command]` | Runs a command on a copy, or opens a shell. |
| `copy [--name N] [-r] <from> <to>` | Copies files with scp; a path starting with `vm:` is on the copy. |
| `desktop [--name N] [--timeout S] <command>` | Runs a command in the logged-in desktop session and returns its output and exit code (below). |
| `screenshot [--name N] [file.png]` | Saves the copy's screen. |
| `env [--name N]` | Prints a copy's settings again. |
| `status` | Bases, copies, every VM running on the host, Docker, free memory and disk. |

`<os>` is `macos`, `windows`, or `ubuntu`. Commands that act on a copy pick the only one up,
or the one `--name` gives.

### What `up` prints

```sh
export TEST_MACHINE_OS=windows
export TEST_MACHINE_HOST=127.0.0.1
export TEST_MACHINE_PORT=2201
export TEST_MACHINE_USER=tester
export TEST_MACHINE_KEY=~/VMs/sandbox/keys/id_ed25519
export TEST_MACHINE_KNOWN_HOSTS=~/VMs/sandbox/machines/sandbox-windows-3f2a/known_hosts
export SANDBOX_MACHINE=sandbox-windows-3f2a
```

A test harness that reads these works the same against a sandbox copy or a real test PC.

### The machines

| OS | Engine | User (password) | Notes |
| --- | --- | --- | --- |
| macOS 15 | Tart, from the Cirrus Labs base image | `admin` (`admin`), sudo without a password | Logged on to the desktop. No sleep, screen saver, or automatic updates. |
| Windows 11 Pro | QEMU, installed from Microsoft's catalog | `tester` (`tester`), a standard user; `admin` (`admin`), an administrator | `tester` is logged on to the desktop. OpenSSH with PowerShell as the shell. No sleep, lock screen, automatic updates, first-run screens, or elevation prompts for administrators. Not activated. |
| Ubuntu 26.04 | QEMU, from the cloud image and cloud-init | `tester` (`tester`), sudo without a password | Logged on to GNOME on Wayland. No lock screen, banners, tours, or automatic updates. |

SSH takes only sandbox's key; the passwords are for the screen (VNC on 127.0.0.1, the port is in
`status`). They are test credentials, not secrets.

### Running in the desktop session

A program started over SSH isn't in the desktop session, so it may get no screen, no stored
credentials, and no privacy permissions. `desktop` runs a command where the logged-in user would:

- **Windows:** a one-time scheduled task with the user's interactive token. The SSH user must be
  the one logged on (`tester`, or `admin` after `up --user admin`).
- **macOS:** a one-time launchd agent in the user's GUI domain.
- **Ubuntu:** a transient unit of the user's systemd, which has the GNOME session's environment.

## Settings

| Variable | Default | Does |
| --- | --- | --- |
| `SANDBOX_HOME` | `~/VMs/sandbox` | Where bases, copies, downloads, and the SSH key live. |
| `SANDBOX_MEMORY_MB` | the host's memory less 5 GB, at most 4096 (Windows 6144): 3072 on an 8 GB host, 4096 for macOS (its minimum) | A VM's memory. |
| `SANDBOX_CPUS` | half the host's CPUs, 2 to 4 | A VM's CPUs. |
| `SANDBOX_MAX_RUNNING` | 1 on hosts with 16 GB or less, else 2 | VMs allowed at once, counting VMs sandbox didn't start. |
| `SANDBOX_RESERVE_MEMORY_MB` | 1024 | Memory left for the host after a VM starts. |
| `SANDBOX_RESERVE_DISK_GB` | 10 | Disk left for the host after a VM grows. |
| `SANDBOX_MACOS_IMAGE` | macOS 15 base, pinned by digest | The Tart image the macOS base clones. |
| `SANDBOX_WINDOWS_ISO` | none | A Windows 11 ISO of your own, instead of the catalog download. |
| `SANDBOX_UBUNTU_RELEASE` | 26.04 | The Ubuntu release. |
| `SANDBOX_SCREEN_WIDTH`, `_HEIGHT` | 1920, 1080 | The screen of QEMU VMs on ARM. |
| `SANDBOX_EFI_CODE`, `SANDBOX_EFI_VARS` | found | UEFI firmware for QEMU, both or neither. |

## Guardrails

- **The host comes first.** Before a VM starts, sandbox refuses when another VM is running past
  `SANDBOX_MAX_RUNNING`, when Docker is running, or when free memory or disk wouldn't leave the
  reserves above.
- **Only its own VMs.** It manages only VMs named `sandbox-*`, and deletes only folders it made
  under `SANDBOX_HOME`.
- **Nothing on the host changes.** No system settings, no `~/.ssh` (each copy has its own
  `known_hosts`), no services. Bases are read-only; copies are overlays (QEMU) or APFS clones
  (Tart).

## Hosts

| Host | Guests | Install |
| --- | --- | --- |
| Mac with Apple silicon | macOS (Tart), Windows 11 ARM64 and Ubuntu arm64 (QEMU with the Hypervisor framework) | `brew install cirruslabs/cli/tart qemu wimlib xorriso` |
| Linux on x86-64 | Windows 11 x64, Ubuntu amd64 (QEMU with KVM) | Debian, Ubuntu: `sudo apt install qemu-system-x86 qemu-utils ovmf wimtools xorriso`. Fedora: `sudo dnf install qemu-system-x86 qemu-img edk2-ovmf wimlib-utils xorriso` |

macOS guests need a Mac. KVM needs hardware virtualization on in the firmware settings, and
your user in the `kvm` group.

## License

[MIT](LICENSE)
