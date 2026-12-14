# Linux

## Containers first

- **Package installs and command-line tests go in throwaway containers**: `ubuntu`, `debian`,
  `fedora`, and the oldest release you support. They start in seconds and leave nothing behind.
  Run as a normal user with `sudo`, not as root, as people do.
- **Test what a container lacks on purpose:** no D-Bus session means no Secret Service, so the
  program's fallback store is what runs; say so in the report.
- Stand in for heavy dependencies a package declares (with an empty package of that name), so the
  package manager has nothing to download, when the test isn't about them.

## A desktop VM only when a session is needed

Use `sandbox up ubuntu` when the test needs what only a logged-in desktop has: a GNOME or other
Wayland session, the user's systemd and its services, the Secret Service, start at login, the
tray, or notifications.

- **The user's systemd** needs `XDG_RUNTIME_DIR=/run/user/$(id -u)` in an SSH session.
  `sandbox desktop` runs a command as a transient unit there, with the session's environment.
- **Wayland apps can't place or read their own windows' positions**; tests that need positions
  need the compositor's help.
- **inotify instances are limited per user** (often 128); many file watchers in one test run can
  fail with "Too many open files". Run fewer at once rather than raising the host's limit.

## Machines

- The sandbox base is Ubuntu from the cloud image, with GNOME on Wayland, `tester` logged on, and
  no lock screen, banners, tours, or automatic updates.
