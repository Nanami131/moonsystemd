#!/usr/bin/env bash
# Compare actual CLI output, including nonzero exits and piped reports.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
profile=${1:-debug}
case $profile in debug|release) ;; *) echo "expected debug or release" >&2; exit 2;; esac
dir=$(mktemp -d _build/parity.XXXXXXXX)
cleanup() {
  if [[ -d "$dir/closed" ]]; then chmod 700 "$dir/closed"; fi
  rm -rf "$dir"
}
trap cleanup EXIT
cases=0

compare() {
  local expected=$1 label=$2 target status
  shift 2
  local -a cli
  for target in native js wasm wasm-gc; do
    local path="_build/$target/$profile/build/cmd/main/main"
    case "$target" in
      native) cli=("$path.exe");;
      js) cli=(node "$path.js");;
      *) cli=(moonrun "$path.wasm" --);;
    esac
    status=0
    "${cli[@]}" "$@" | cat > "$dir/$label.$target" || status=$?
    if [[ $status != "$expected" ]]; then
      echo "$label ($target) returned $status, expected $expected" >&2
      head -c 500 "$dir/$label.$target" >&2
      exit 1
    fi
    test -s "$dir/$label.$target"
    cmp "$dir/$label.native" "$dir/$label.$target"
  done
  cases=$((cases + 1))
}

a=examples/rollout/before
b=examples/rollout/after
compare 0 clean audit --fail-on warning "$a"
compare 0 default audit examples/incident
compare 1 blocked audit --fail-on error "$b"
compare 1 audit-json audit --format json --fail-on warning "$b"
compare 1 audit-sarif audit --fail-on error --format=sarif "$b"
compare 0 bind-clean audit --fail-on warning examples/bind/before
compare 1 bind-json audit --format json --fail-on error examples/bind/after
compare 1 bind-sarif audit --format sarif --fail-on error examples/bind/after
compare 1 bind-diff diff --format json --fail-on regression examples/bind/{before,after}
compare 0 bind-revert diff --fail-on regression examples/bind/{after,before}
compare 0 layers audit --layered --format json examples/roots/{etc,run,lib}
compare 1 delta diff --format json --fail-on regression "$a" "$b"
compare 0 reverse diff --fail-on regression "$b" "$a"
compare 1 change diff --fail-on change "$b" "$a"
compare 0 identical diff --fail-on change "$a" "$a"
compare 0 parse parse --json --dropin examples/10-replace.conf --instance blue examples/queue-worker@.service
compare 0 timers timers --json --from 2027-01-04T08:59:59Z --iterations 4 examples/schedule
compare 2 invalid-timer timers examples/incident
compare 0 calendar calendar --from 2026-12-31T23:59:59Z --iterations=5 --json 'Fri *-*~01..07 18:00:00'
compare 0 span timespan --json '9223372036854775807us'
compare 2 grammar calendar --json '24:00'
compare 2 missing parse "$dir/absent.service"
printf '[Service\n' > "$dir/bad.service"
compare 2 syntax diff "$a" "$dir/bad.service"
printf '\377' > "$dir/nonutf.service"
compare 2 encoding parse "$dir/nonutf.service"

# Some environments can still read mode 000 files. Probe before asserting.
mkdir "$dir/closed"
printf '[Unit]\n' > "$dir/denied.target"
chmod 000 "$dir/closed" "$dir/denied.target"
if [[ ! -r "$dir/denied.target" ]]; then
  compare 2 denied audit "$dir/denied.target"
fi
if [[ ! -r "$dir/closed" ]]; then
  compare 2 closed audit "$dir/closed"
fi
chmod 700 "$dir/closed"
if [[ ${2:-} == --system-units ]]; then
  units=()
  for file in /lib/systemd/system/*.{service,socket,timer,path}; do
    if [[ -f "$file" && ! -L "$file" ]]; then units+=("$file"); fi
  done
  test "${#units[@]}" -gt 0
  for format in text json sarif; do
    compare 0 "host-$format" audit --format "$format" "${units[@]}"
  done
  echo "${#units[@]} regular files from /lib/systemd/system"
fi

# Validate each SARIF result against the corresponding JSON finding.
node - "$dir" <<'JS'
const fs = require("node:fs");
const assert = require("node:assert/strict");
const path = name => process.argv[2] + "/" + name + ".native";
const read = name => JSON.parse(fs.readFileSync(path(name), "utf8"));
for (const prefix of ["audit", "bind", "host"]) {
  if (!fs.existsSync(path(prefix + "-json"))) continue;
  const report = read(prefix + "-json");
  const sarif = read(prefix + "-sarif");
  assert.equal(sarif.version, "2.1.0");
  const run = sarif.runs[0];
  assert.equal(run.columnKind, "utf16CodeUnits");
  assert.deepEqual(run.properties.activations, report.activations);
  assert.deepEqual(run.properties.layers, report.layers);
  assert.equal(run.results.length, report.findings.length);
  report.findings.forEach((f, i) => {
    const r = run.results[i];
    const loc = r.locations[0].physicalLocation;
    assert.equal(run.tool.driver.rules[r.ruleIndex].id, f.rule_id);
    assert.equal(r.ruleId, f.rule_id);
    assert.equal(r.level, f.level);
    assert.equal(r.message.text, f.message);
    const checkPosition = (loc, file, line, column) => {
      assert.equal(loc.region.startLine, line);
      assert.equal(loc.region.startColumn, column);
      assert.equal(decodeURIComponent(loc.artifactLocation.uri).replace(/^file:\/\//, ""), file);
    };
    checkPosition(loc, f.file, f.line, f.column);
    assert.equal(r.relatedLocations.length, f.evidence.length);
    f.evidence.forEach((d, j) => {
      const related = r.relatedLocations[j];
      assert.equal(related.id, j + 1);
      assert.equal(related.message.text, d.message);
      checkPosition(related.physicalLocation, d.source, d.line, d.column);
    });
  });
  console.log(prefix, report.units.length, "units,", report.activations.length,
    "activations,", report.errors, "errors,", report.warnings, "warnings");
}
const collision = read("bind-json").findings[0];
assert.equal(collision.rule_id, "socket-listen-conflict");
assert.equal(collision.file, "examples/bind/after/shell.socket.d/60-public.conf");
assert.equal(collision.line, 3);
assert.deepEqual(collision.evidence.map(d => [d.source, d.line]), [
  ["examples/bind/after/console.socket", 2], [collision.file, 4],
]);
assert.deepEqual(read("bind-diff").introduced, [collision]);
const delta = read("delta");
assert.equal(delta.regression, true);
assert.equal(delta.changes[0].after_score, 6.7);
assert.equal(delta.introduced.length, 5);
assert.equal(read("layers").layers[0].shadowed[0], "examples/roots/lib/worker.service.d/20.conf");
JS
echo "$profile: $cases CLI cases matched across native, js, wasm, wasm-gc"
