#!/usr/bin/env bash
# Check the actual archive and compile a separate consumer from its contents.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
version=$(awk -F '"' '/^version =/ {print $2}' moon.mod)
archive="_build/publish/nanami131-moonsystemd-$version.zip"
dir=$(mktemp -d _build/package.XXXXXXXX)
trap 'rm -rf "$dir"' EXIT
git ls-files | grep -v '^\.' | sort > "$dir/expected"
unzip -Z1 "$archive" | sort > "$dir/actual"
diff -u "$dir/expected" "$dir/actual"
unzip -q "$archive" -d "$dir/moonsystemd"
cd "$dir"
mkdir consumer
echo 'members = ["moonsystemd", "consumer"]' > moon.work
cat > consumer/moon.mod <<EOF_MOD
name = "sample/consumer"
version = "0.1.0"
import {
  "nanami131/moonsystemd@$version",
}
EOF_MOD
cat > consumer/moon.pkg <<'EOF_PKG'
import {
  "nanami131/moonsystemd" @sd,
}
pkgtype(kind: "executable")
options(link: { "native": { "cc-link-flags": "-lpthread" } })
EOF_PKG
cat > consumer/main.mbt <<'EOF_MBT'
fn main {
  let set = @sd.resolve_units([
    { path: "sync.path", text: "[Path]\nPathChanged=/run/inbox" },
    { path: "sync.service", text: "[Service]\nExecStart=/bin/sync" },
  ])
  for edge in set.audit().activations {
    println("\{edge.trigger} -> \{edge.target}")
  }
}
EOF_MBT
cd consumer
for target in wasm wasm-gc js native; do
  result=$(moon run . --frozen --target "$target")
  test "$result" = "sync.path -> sync.service"
  echo "$target: $result"
done
