# Safety

## The owner's machine

- **The machine you work on is not a test machine.** Don't install, run, update, or uninstall
  the software under test there, and don't run its integration tests against the real home
  folder. A broken build can sign the owner out, move their windows, replace a file their
  installed copy uses, or leave a background service behind.
- **Leave their setup alone.** No changes to system settings, privacy grants (Accessibility,
  Screen Recording, Full Disk Access), login items, keyboard settings, service managers
  (launchd, systemd, Task Scheduler), `~/.ssh`, shell startup files, or `PATH`.
- **Never quit, open, or restart the owner's apps**, and never type into their terminals.
- **An installed copy is theirs.** If the owner runs a release of the software you're testing,
  leave it, its settings, and its data alone.
- **Tests that run on the host use throwaway homes.** Point `HOME` and the app's own home
  variable at a fresh temporary folder, use a file-based stand-in for the OS credential store,
  and skip anything that registers with the service manager.

## Accounts

- **Never the owner's real accounts**, on any machine. Their keychain or credential-store
  items, app logins, API keys, and tokens stay where they are. Don't copy them into a VM.
- **Invent accounts.** Use fake account names, made-up tokens, and local fake servers. Where a
  real service must be reached, ask for a dedicated test account; never borrow a real one.
- **Never print a secret**, put it in a command line, or write it into a log or report.

## Endpoints

Software that talks to an AI or other paid API can spend real money or act on a real account
from a test machine. Unless the test is about that service:

- **Block it in the guest's hosts file** before anything runs:
  - macOS and Linux: `echo '0.0.0.0 api.example.com' | sudo tee -a /etc/hosts`
  - Windows (as admin): `Add-Content C:\Windows\System32\drivers\etc\hosts '0.0.0.0 api.example.com'`
- Block every host the software calls (its API, its auth server, its telemetry). Read the code or
  watch its connections to find them.
- **Check the block took:** `curl -sS -m 5 https://api.example.com` must fail to connect.
- Point the software at a local fake server through its own settings when it has them.

## Dialogs on the host

- **A test that runs on the host must never pop a window or dialog on the owner's desktop.**
  If it would, it belongs on a test machine.
- **A fake macOS app bundle must be a whole bundle.** A test that makes `Foo.app` by copying a
  binary into `Contents/MacOS` must also write `Contents/Info.plist` (with
  `CFBundleExecutable`, `CFBundleIdentifier`, `CFBundlePackageType` `APPL`) and sign it ad hoc
  (`codesign --force --sign - Foo.app`). Otherwise, as soon as anything asks Launch Services or
  the window server about it, macOS shows "Foo is damaged and can't be opened" on the user's
  desktop. Check with `codesign --verify Foo.app` and by watching the screen during the test.
- Prompts nobody sees still block: a keychain or permission prompt on a headless machine stalls
  the call that raised it until it times out. Design tests so none appear, and when one does,
  take a screenshot to find it.

## Deleting things

- **No `rm -rf`**, on the host or in a machine. Delete files by name; move a folder you made to
  the Trash (`mv dir ~/.Trash/`); or let `sandbox down` throw the whole machine away.
- Scripts that must delete a tree do it through one helper that refuses any path outside the
  temporary folder they created.
- Only manage what you created: VMs named `sandbox-*`, folders you made. Never `tart delete`,
  `docker rm`, or `kill` something you didn't start.

## Permission prompts

The agent harness may still ask the owner before some actions even in its most permissive
mode: deleting outside the project, editing its own settings, some network or credential
actions. Don't try to get around a prompt by rewording the command. Prefer the path that needs
none (a scratch folder, a throwaway machine); when the action really is needed and nobody is
there to answer, stop and report what's waiting rather than skipping it silently.
