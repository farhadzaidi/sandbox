# The host

## Memory and disk

- **Check before a VM starts.** macOS: `memory_pressure` (the free percentage) and `df -h ~`.
  Linux: `free -m` and `df -h ~`. `sandbox up` checks this and refuses when the VM wouldn't fit
  with headroom to spare; don't lower the reserves to get past it.
- **One VM at a time on a small host.** On an 8 GB machine, a VM plus a build plus a browser has
  crashed the host. Close what you don't need, and run the build before the VM, not alongside.
- **Size the VM to the work.** 4 GB is enough for most installer and app tests; give more only
  when the test needs it.
- **Stop the VM as soon as the run is done**, and check with `sandbox status` that nothing is left
  running.
- **Watch the disk during long runs.** A Windows base takes about 15 GB, a macOS image about
  30 GB, and copies grow with what the test writes. Leave at least 10 GB free.

## Docker

- **Never run Docker alongside a VM.** Both reserve memory up front; together they starve the host.
- **Quit Docker gracefully** when you're done with it, or before a VM: `osascript -e 'quit app
  "Docker"'` on macOS, `sudo systemctl stop docker` on Linux. Never kill its processes; a killed
  Docker Desktop can corrupt its disk image.
- Only quit a Docker you started, or one the owner said you may stop.
- **Use containers for what they're good at:** Linux package installs and command-line tests
  ([linux.md](linux.md)). They don't give you a desktop session or a service manager by default.

## Where to build

- **Prefer CI-built artifacts.** A release dry run's files are what users get, signed and packaged
  the same way. Download them (`gh run download <run id> --dir <scratch folder>`) and test those.
- **Building inside a VM is slow** and needs a toolchain installed there. When you need a build
  of your own, cross-compile on the host (for example `cargo xwin` for Windows) and copy the
  result in.
- **Serve release files locally** to an install script through its own override for where
  releases live, laid out as the real host lays them out, rather than editing the script.
- Check artifacts against their checksums before and after copying them in.

## Long runs

- Run builds, base creation, and test suites in the background with output to a file; check the
  file, not a terminal.
- A step that can hang (a VM boot, a desktop task) needs a timeout and a screenshot on failure.
