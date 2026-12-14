# The two checks

VM testing is smoke testing: a person trying the program the way a user would, on each OS, looking
for what only that OS shows. It is not where features are tested in depth; unit and integration
tests, CI, and the developer's own daily use do that. Day-to-day development needs no VM testing.

Every OS gets the same treatment. Run each check on every OS the host can run.

## Which OSes a host can run

Each host tests its own architecture, at full speed on its hypervisor:

| Host | OSes it tests |
| --- | --- |
| Mac with Apple silicon | macOS, Windows 11 on Arm64, Ubuntu on Arm64 |
| Linux PC, x86-64 | Windows 11 on x64, Ubuntu on x64 |

macOS can't be tested from a Linux PC, and Intel Macs aren't worth a test of their own. An
architecture no host here has is covered by CI's builds; say in the report which OS and
architecture pairs weren't run.

## OS check

**When:** on request, for a major change (a new OS integration, a rewrite of how the program
starts, stores data, or draws its window) or a brand-new project.

**What:** on each OS the host can run, install a build the usual way, then use the program
normally for a while: its main tasks, its settings, quitting and starting it again, a restart of
the machine if it runs at login. Look for what differs by OS:

- windows, menus, tray or menu-bar items, notifications, scaling, and dark mode;
- file locations, paths with spaces, line endings, and permissions;
- background services and start at login;
- permission prompts and what happens when the user says no;
- keyboard shortcuts and input;
- error messages that name the wrong OS's terms.

Write down each problem with a screenshot and the steps to reproduce it. Don't fix it on the
test machine.

## Release check

**When:** every release, after CI is green and a signed dry run has built every OS.

**What:** on each OS the host can run, take the dry run's files and install them through
**every install method the project ships**, each on a fresh copy:

- each installer and package (for example a disk image, an installer package, an MSI, a setup
  program, `.deb`, `.rpm`);
- each archive, unpacked the way the README says;
- each install script, pointed at the dry run's files served locally through the script's own
  setting for where releases live;
- each package manager, through a local tap or repository holding the dry run's files.

Then, for each method, click around what installing touches:

1. **Install.** It lands where it should, adds its shortcut or command, and nothing asks for more
   rights than it needs. Note what the OS shows for a download (Gatekeeper, SmartScreen).
2. **First run.** Permission prompts and first-run setup appear and work, and saying yes makes
   it work at once.
3. **Upgrade** from the previous release's files to the dry run's, with the program running:
   settings kept, the program restarted on the new version, permissions kept.
4. **Uninstall** through each way the project offers (its own command, the uninstall script, the
   OS's uninstaller): nothing left behind (files, services, `PATH` entries, login items), and
   settings kept or deleted as promised. Uninstalling again says there's nothing to remove.

Also check the checksums of the files against the release's checksum file.

This is not feature testing: one pass through each step, on each method, on each OS.

## Reporting

One line per OS and method, pass or fail, with the evidence ([evidence.md](evidence.md)). Any
failure blocks the release until it's fixed or the owner decides otherwise.
