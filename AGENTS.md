# Working in sandbox

sandbox gives agents clean, throwaway test machines, and a guide for testing on them. Read
[README.md](README.md) for the commands. To *test software* on a machine, follow
[skill/test-machines/SKILL.md](skill/test-machines/SKILL.md); this file is for changing
sandbox itself.

## Layout

| Path | What's in it |
| --- | --- |
| `bin/sandbox` | The command: parses the command line and dispatches. |
| `lib/common.sh` | Settings, messages, the host checks (memory, disk, Docker, running VMs), names, and the one guarded folder delete. |
| `lib/host.sh` | Everything that depends on the host: OS, architecture, QEMU's accelerator, machine, and firmware. |
| `lib/qemu.sh`, `lib/tart.sh` | Starting, stopping, and screenshotting each kind of VM. |
| `lib/ssh.sh` | SSH and scp into a machine. |
| `lib/machine.sh` | The commands themselves. |
| `lib/vnc.py` | A small VNC client, for the macOS Recovery steps nothing else can reach. |
| `os/<os>/` | Building each base, and the scripts that run inside its machines. |
| `skill/test-machines/` | The guide for agents. |
| `tests/` | `lint.sh` (shellcheck and parse checks) and `cli.sh` (the command line and guardrails, no VM). |

## Rules

- **The host is not a test machine.** Never change the host's settings, services, `~/.ssh`, or
  anything outside `SANDBOX_HOME` and Tart's `sandbox-*` VMs.
- **Only `sandbox-*`.** Every VM sandbox makes is named with the prefix, and every command that
  stops or deletes refuses anything without it.
- **No `rm -rf`.** Delete files by name, and folders only through `remove_tree`, which refuses
  anything outside the folders sandbox makes.
- **Check the host before a VM starts** (`check_host`), and keep one VM at a time on small hosts.
- **Unattended.** `create` never waits for a person. When a step can fail, it says what failed,
  where the log or screenshot is, and how to clean up.
- **Bash, Python's standard library, and the host's own tools.** No new dependencies.
- Comments say why, in a line or two. Messages are plain sentences that say what to do.

## Checks

```sh
tests/lint.sh
tests/cli.sh
```

A change to a base or to how machines start also needs a real run: `sandbox create <os>
--replace`, then `up`, `desktop`, `screenshot`, and `down`, with `status` before and after.
Say in your report which OSes you ran.

## Adding a lesson

Lessons live in the guide, in the reference for the OS or topic they belong to
([skill/test-machines/references/](skill/test-machines/references/)). Write each as a general
rule, with why and how to check it; no project or person names.
