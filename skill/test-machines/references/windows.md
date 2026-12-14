# Windows

## The desktop session vs SSH

- **An SSH session has no desktop.** Windows runs it as a non-interactive logon: windows it opens
  are invisible, input can't reach it, and a key logon has no password, so Credential Manager
  refuses to store or read anything. GUI tests, the credential store, notifications, and anything
  that must run as the logged-on user go through `sandbox desktop`.
- **How that works:** a one-time scheduled task with the user's interactive token, registered
  through the Task Scheduler's COM interface (a standard user's SSH session can't reach the
  ScheduledTasks cmdlets), which writes its output to a file the SSH side reads, then is deleted.
  The SSH user must be the one logged on to the desktop.
- **Give each run its own output file.** A program the command starts in the background keeps the
  redirected file open, and the next run can't overwrite it.
- **Scripts don't run by default.** A fresh Windows refuses `.ps1` files (the execution policy is
  Restricted). Pass `-ExecutionPolicy Bypass` to `powershell`, or run
  `Set-ExecutionPolicy -Scope Process Bypass` first in the session; don't change the machine-wide
  policy, since a harness that only works where someone did is broken on a fresh machine.
- **WMI refuses a standard user over SSH.** `Get-CimInstance` returns "Access denied" there; read
  the registry or environment instead (for example `HKLM:\SOFTWARE\Microsoft\Windows
  NT\CurrentVersion` for the version, `$env:PROCESSOR_ARCHITECTURE` for the architecture).
- **Sent input stops at elevated windows.** While a window running as administrator is in front,
  input from a normal process is dropped; tests wait for such windows to close.

## Users

- **Test as a standard user.** Most people aren't administrators, and per-user installers,
  `HKCU`, and `%LOCALAPPDATA%` behave differently from an admin session. The sandbox base logs a
  standard user on; `sandbox up windows --user admin` gives an administrator, with elevation
  prompts off, when a test needs one.

## Replacing and removing a running program

- **A running .exe can't be overwritten or deleted, but it can be renamed.** An updater or
  uninstaller renames the running file aside, then deletes it after the process exits (a small
  hidden helper that waits for it), falling back to delete-at-restart. Test install, update, and
  uninstall with the program running, then check after a few seconds that nothing is left.
- Antivirus may hold a freshly written executable for a moment; a step that replaces one retries
  briefly rather than failing.

## SmartScreen and downloads

- **Unsigned downloads get "Windows protected your PC".** A browser marks a download with the
  Mark of the Web; `irm … | iex`, `curl`, and `scp` don't. Mark a file as downloaded before
  opening it, to see what users see:
  `Set-Content -Path file.exe -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"`
- Note exactly what the dialog says (and whether "More info → Run anyway" appears) for the
  release notes.

## The Path

- **A Path change reaches only new terminals.** Changing the user `Path` in `HKCU\Environment`
  doesn't change running shells, and an SSH session keeps the environment it started with. Check
  "a new terminal finds the command" with a new SSH session or a desktop task, and check the
  registry value too: the folder added once, removed on uninstall, and the other entries kept in
  order.

## Task Scheduler and other OS tools

- **Don't parse localized text.** `schtasks` and many tools print messages in the display
  language, so matching "cannot find the file" fails on a non-English system. Use exit codes,
  HRESULTs, or the COM or PowerShell interfaces instead, and test with the message changed if you
  can't avoid one.
- A scheduled task registered by a standard user runs only while that user is logged on; test
  logon tasks by restarting the machine and waiting for the desktop.

## Machines

- The sandbox base is Windows 11 Pro, not activated, with automatic updates, sleep, the lock
  screen, and first-run screens off. Its OpenSSH server's shell is Windows PowerShell 5.1.
- A copy boots in about a minute; `up` waits for the desktop before it returns.
