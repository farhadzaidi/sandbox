---
name: test-machines
description: >-
  Test software on a real machine that isn't the owner's: a throwaway macOS, Windows, or Ubuntu
  VM, or a dedicated test PC. Covers getting a clean machine (sandbox create/up/down), keeping
  the owner's machine and accounts out of it, sizing work to the host, running in the desktop
  session, installers and permissions on each OS, flaky tests, and reporting evidence, for the
  two kinds of machine testing: an OS check after a major change and a release check of every
  install method before each release. Use when asked to test an app, installer, install script,
  uninstall, update, release, or OS integration on macOS, Windows, or Linux, or to run a
  project's tests on a test machine or VM.
---

# Testing on a test machine

A test machine is any machine whose state nobody minds losing: a throwaway copy of a sandbox
base, or a test PC set aside for it. The owner's own machine never is, and neither are their
accounts.

## When to test on a machine

- **Day to day: don't.** The developer's own use and CI cover ordinary changes.
- **OS check**, on request, for a major change or a new project: use the program normally on
  every OS the host can run, looking for OS-specific problems.
- **Release check**, every release: after CI and a signed dry run, install the dry run's files
  through every install method the project ships, on every OS the host can run, and go through
  install, first run, upgrade, and uninstall.

Both are smoke tests, not feature tests, and every OS gets the same treatment. Each host tests
its own architecture: a Mac with Apple silicon runs macOS, Windows, and Ubuntu on Arm64; an
x86-64 Linux PC runs Windows and Ubuntu on x64. [checks.md](references/checks.md) says what each
check covers.

## The rules

These hold for every run. The references explain each.

1. **Never on the owner's machine or accounts.** Don't run the software under test, its
   installer, or its tests against the owner's real home, logins, keychain or credential store,
   service manager, or apps ([safety](references/safety.md)).
2. **Fake accounts, blocked endpoints.** The machine uses invented accounts, and the real
   services the software would call are blocked in its hosts file unless the test is about them.
3. **Nothing pops up on the owner's desktop.** A test that runs on the host must not open
   windows or dialogs there.
4. **One VM at a time on a small host, and check first.** Free memory and disk before a VM
   starts; never Docker alongside a VM; quit Docker gracefully ([host](references/host.md)).
5. **A fresh copy per run.** `sandbox up`, test, collect evidence, `sandbox down`.
6. **Prefer CI-built artifacts.** Test the files users will get, built by CI, rather than
   building inside the VM.
7. **No flaky tests.** A test that fails sometimes has a cause. Find it
   ([evidence](references/evidence.md)).
8. **No `rm -rf`.** Delete files by name, move folders to the Trash, or throw the machine away.
9. **Report evidence.** Commands, exit codes, output, screenshots, versions, checksums.

## The loop

```sh
sandbox status                      # nothing else running? enough memory and disk?
eval "$(sandbox up windows)"        # fresh copy; exports TEST_MACHINE_HOST, _PORT, _USER, _KEY, _KNOWN_HOSTS, _OS
# ... set it up: fake accounts, blocked endpoints (references/safety.md)
# ... copy the artifacts in, run the project's harness or the steps by hand
sandbox screenshot evidence/after-install.png
sandbox down                        # and check: sandbox status shows nothing left
```

- Run anything that takes more than a few seconds (builds, `create`, test suites) in the
  background with its output in a file, and watch the file.
- No base yet? `sandbox create <os>` builds one, unattended: run it in the background.
- A project's own harness reads `TEST_MACHINE_*`, so it runs the same against a copy or a real
  test PC. When it needs something `up` doesn't give (another user, SIP off), say so rather than
  changing the base by hand.
- GUI, credential-store, and logon-task tests run in the desktop session, not over SSH:
  `sandbox desktop <command>` ([Windows](references/windows.md),
  [macOS](references/macos.md)).

## References

| Read | For |
| --- | --- |
| [checks.md](references/checks.md) | The OS check and the release check: when, which OSes, what to try. |
| [safety.md](references/safety.md) | The owner's machine and accounts, fake accounts, blocked endpoints, dialogs on the host, deleting things, permission prompts. |
| [host.md](references/host.md) | Memory and disk, one VM at a time, Docker, where to build. |
| [macos.md](references/macos.md) | Privacy permissions, the keychain, quarantine and Gatekeeper, notarization, the desktop session. |
| [windows.md](references/windows.md) | The desktop session vs SSH, running executables and file locks, SmartScreen, the Path, Task Scheduler, standard users. |
| [linux.md](references/linux.md) | Containers for packages, a desktop VM only when a session is needed. |
| [evidence.md](references/evidence.md) | Flaky tests, and what a report shows. |

## Adding a lesson

When a run teaches something, add it to the reference it belongs to, under the heading that
fits: one rule in bold, then why, then how to check it. Keep it general, with no project,
product, or person names, so it helps the next project too.
