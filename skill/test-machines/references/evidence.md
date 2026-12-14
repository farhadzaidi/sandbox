# Evidence

## Flaky tests

- **A test that fails sometimes is telling you something.** Never rerun until it passes and call
  it flaky. Find the cause: a race, a timeout too tight for a slow machine, leftover state from
  an earlier run, a resource limit, an order dependence.
- **Reproduce it.** Run it many times in a loop on a fresh copy, collecting the logs of each
  failure. A failure that shows only in a VM is often real on slow user machines.
- Typical causes worth checking first:
  - a process still shutting down when the next step talks to it (it answers "stopping", or
    closes the connection without answering): treat "on its way out" as the success it is;
  - a fixed sleep instead of waiting for a condition;
  - state from the previous run (a copy reused instead of a fresh one);
  - a dialog on screen catching input.
- Fix the cause, add a test that fails without the fix, and say in the report what it was.

## What a report shows

For each check, per OS and per install method:

- **What ran:** the command lines, the machine (`sandbox status` or the OS version), the
  artifact (run ID, file name, checksum).
- **What happened:** exit codes and the relevant output, verbatim.
- **What it looked like:** screenshots of every dialog and of the result
  (`sandbox screenshot file.png`), named for the step.
- **What's left:** after uninstall and after `sandbox down`, what you checked and found.
- **What wasn't run**, and why.

Keep screenshots and logs in a folder outside the repository unless the project asks for them.
Never put a secret in a report.
