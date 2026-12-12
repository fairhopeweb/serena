#!/usr/bin/env bash
# End-to-end smoke check with two disposable Swift packages, no external dependencies.
set -euo pipefail
script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-api.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/serena-api-fixture.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export SERENA_API_SKIP_MACROS=0
package="$work/source"
addon="$package/Macros"
mkdir -p "$package/Sources/Shared" "$package/Sources/Facade" "$addon/Sources/AddOn"
cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version: 6.4
import PackageDescription
let package = Package(
  name: "Root", platforms: [.macOS("27.0")],
  products: [.library(name: "Demo", targets: ["Facade"])],
  targets: [.target(name: "Shared"), .target(name: "Facade", dependencies: ["Shared"])]
)
SWIFT
cat > "$addon/Package.swift" <<'SWIFT'
// swift-tools-version: 6.4
import PackageDescription
let package = Package(
  name: "Extras", platforms: [.macOS("27.0")],
  products: [.library(name: "Extra", targets: ["AddOn"])],
  targets: [.target(name: "AddOn")]
)
SWIFT
cat > "$package/Sources/Facade/Exports.swift" <<'SWIFT'
/*
@_exported public import struct Shared.Backend
*/
@_exported public import struct Shared.Event
SWIFT
shared="$package/Sources/Shared/Event.swift"
extension="$addon/Sources/AddOn/API.swift"
printf '%s\n' 'public struct Event { public var name: String { "" } }' \
  'public struct Backend {}' > "$shared"
printf 'public extension String { func sample() {} }\n' > "$extension"

bash "$script" snapshot "$work/base" "$package"
bash "$script" diff "$work/base" "$work/base"
if grep -Fq 'Backend' "$work/base/api.txt"; then
  echo 'The inventory included a commented-out export' >&2
  exit 1
fi
printf 'public struct Event { public var name: Int { 0 } }\npublic struct Backend {}\n' > "$shared"
printf 'public struct Replacement {}\n' > "$extension"
bash "$script" snapshot "$work/candidate" "$package"
code=0
bash "$script" diff "$work/base" "$work/candidate" > "$work/diff" || code=$?
cat "$work/diff"
[[ $code == 1 ]]
grep -Fq -- '- AddOn.String.sample()' "$work/diff"
grep -Fq -- '+ AddOn.Replacement' "$work/diff"
grep -Fq -- '- Shared.Event.name' "$work/diff"
grep -Fq -- '+ Shared.Event.name' "$work/diff"
