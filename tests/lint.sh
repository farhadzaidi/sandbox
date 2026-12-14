#!/usr/bin/env bash
# Lints every shell script with shellcheck and checks the Python and PowerShell parse.
set -euo pipefail
cd "$(dirname "$0")/.."
shellcheck -x -P lib:os bin/sandbox lib/*.sh os/*/*.sh tests/*.sh
python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' lib/vnc.py
if command -v pwsh >/dev/null; then
    for script in os/windows/*.ps1; do
        pwsh -NoProfile -Command "\$errors = \$null; [System.Management.Automation.Language.Parser]::ParseFile('$script', [ref]\$null, [ref]\$errors) | Out-Null; if (\$errors) { \$errors; exit 1 }"
    done
fi
echo "lint: ok"
