#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/bezel-tests.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
options=(-sdk "$(xcrun --sdk macosx --show-sdk-path)" -target "$(uname -m)-apple-macosx14.0"
         -swift-version 6 -parse-as-library -module-cache-path "$scratch/modules")
core=(Sources/AppleLicense.swift Sources/Catalog.swift Sources/PSDInstaller.swift Sources/WatchState.swift Tests/PSDFixture.swift)

xcrun swiftc "${options[@]}" "${core[@]}" Tests/RegressionChecks.swift -o "$scratch/regressions"
"$scratch/regressions"
xcrun swiftc "${options[@]}" "${core[@]}" Sources/MonitorRuntime.swift Tests/RuntimeChecks.swift -o "$scratch/runtime"
"$scratch/runtime"
xcrun swiftc "${options[@]}" "${core[@]}" Sources/MonitorRuntime.swift Tests/RevisionChecks.swift -o "$scratch/revisions"
"$scratch/revisions"
