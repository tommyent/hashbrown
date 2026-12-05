#!/bin/zsh
# Makes and signs the keys that hide the supporter's spot. The private signing key stays in the Keychain.
# The tool is kept in .build so the Keychain's "Always Allow" sticks between runs.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN=.build/license-tool
if [[ ! -x $BIN || scripts/license.swift -nt $BIN || Sources/HashbrownCore/LicenseKey.swift -nt $BIN ]]; then
  mkdir -p .build
  swiftc -parse-as-library -O -module-name License Sources/HashbrownCore/LicenseKey.swift scripts/license.swift -o $BIN
fi
$BIN "$@"
