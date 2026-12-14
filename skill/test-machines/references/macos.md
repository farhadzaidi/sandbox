# macOS

## The desktop session

- **SSH isn't the desktop session.** A process started over SSH may be refused the window
  server, screen capture, or privacy permissions, and macOS judges permissions by the
  *responsible* process, which for a child of `sshd` is not your program. Run GUI work with
  `sandbox desktop` (a one-time launchd agent in the user's GUI domain), or start apps with
  `open`, which makes the app responsible for its own permissions.
- **Clear system dialogs before GUI tests.** A leftover alert covers test windows and catches
  their clicks: `killall UserNotificationCenter`. Take a screenshot first, so you know what it said.

## Privacy permissions (TCC)

- **A grant belongs to a code identity**, the app's designated requirement, not its path. An app
  signed ad hoc gets a new identity with every build, so macOS asks again after each rebuild and
  the old grant lingers unused. Sign development builds with one stable identity (a local
  self-signed certificate, or Developer ID) so a grant survives rebuilds.
- **A test machine can't click "Allow" for you.** With System Integrity Protection off
  (`sandbox create macos --sip off`), a test can grant a permission by writing the system TCC
  database with the app's requirement, then restarting `tccd`:
  ```sh
  codesign -d -r- App.app 2>&1 | sed -n 's/^designated => //p' > req.txt
  csreq -r req.txt -b req.bin
  sudo sqlite3 '/Library/Application Support/com.apple.TCC/TCC.db' \
    "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, csreq, flags)
     VALUES ('kTCCServiceAccessibility', 'com.example.App', 0, 2, 4, 1, X'$(xxd -p req.bin | tr -d '\n')', 0);"
  sudo killall tccd
  ```
  With SIP on, nothing can; test the prompt itself instead, by hand on the screen.
- **A program that sends input needs its own grant.** WindowServer drops synthetic keys and clicks
  unless the *responsible* process may post events (`kTCCServicePostEvent`). A test runner started
  by the desktop runner (a launchd job) is its own responsible process, so grant it by path
  (client_type 1, csreq NULL) for `kTCCServicePostEvent`. Through `tart exec` the agent is
  responsible and already has Accessibility, which hides the missing grant until the harness runs
  on a real Mac. `sudo log show --predicate 'process == "tccd"'` names the denied client.
- **Uninstalling may take the grant away.** Grant again before each scenario that follows an
  uninstall, rather than relying on order.
- **Test the prompt too**, once per release: on a fresh copy, the first run should ask, and
  saying yes should make the feature work without a restart.

## The keychain

- **"Always Allow" is per code identity too.** An item lets a program read it without asking only
  when the program's partition is on the item's list. A program signed without an Apple team has
  the partition `cdhash:<hash>`, which changes with every build, so every update asks again. A
  Developer ID build's `teamid:` partition stays the same across updates; a program that goes
  through `/usr/bin/security` has its `apple-tool:` partition, the same for every build.
- **A prompt nobody sees hangs the read** until it times out. On a test machine, take a screenshot
  when a keychain call stalls; on the host, never let a test touch the real keychain.
- Test updates over an existing install: the first read after the update must not ask.

## Downloads: quarantine, Translocation, Gatekeeper

- **Test downloads as downloads.** A browser marks a downloaded file with
  `com.apple.quarantine`; `curl` and `scp` don't, so a file copied into a VM skips Gatekeeper
  entirely. Mark it as a browser would before opening it:
  `xattr -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;" file`
- **App Translocation:** a quarantined app opened from where it was unpacked runs from a random
  read-only path until Finder moves it. Code that looks for files next to itself, or updates
  itself in place, breaks there. Test opening it before and after moving it to /Applications.
- **Gatekeeper refuses unsigned, quarantined apps.** A dry run's unsigned build will be refused
  once quarantined; remove the attribute for those (`xattr -dr com.apple.quarantine App.app`) and
  say so in the report. The signed and notarized files are tested quarantined.

## Signing and notarization

```sh
codesign --verify --deep --strict -vv App.app       # the signature holds
spctl -a -vv -t exec App.app                        # "accepted", "source=Notarized Developer ID"
spctl -a -vv -t install Installer.pkg               # for an installer package
pkgutil --check-signature Installer.pkg
xcrun stapler validate App.app                      # the ticket is stapled (also .dmg, .pkg)
```

A machine with no network checks only the stapled ticket, so check stapling.

- `spctl -t exec` rejects a bare command-line program ("does not seem to be an app") even when
  it's notarized; check its signature with `codesign -dvv` (the Developer ID authority) and test
  that it runs quarantined after a download, which is what a person meets.
- With SIP off, Gatekeeper assessments report `override=security disabled`; test Gatekeeper on a
  SIP-on base (`sandbox create macos` without `--sip off`, kept as a separate base or rebuilt).

## Machines

- Copies of one base share its machine identity (serial number and provisioning UDID), so a
  development provisioning profile that lists it works on every copy.
- The Tart guest agent (`tart exec`) runs in the user's session, but a real test Mac has no
  agent: harnesses use SSH plus the desktop runner, so they work on both.
