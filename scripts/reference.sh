#!/usr/bin/env bash
# The normalization and diagnostic wording below are for systemd 245.
set -euo pipefail
cd "$(dirname "$0")/.."
export TZ=UTC LC_ALL=C
ms=_build/native/debug/build/cmd/main/main.exe
test -x "$ms" || { echo "Run moon build --target native first" >&2; exit 2; }
systemd-analyze --version | sed -n '1p'
calendars=0
durations=0
for expr in 'Mon..Fri *-*~01 18:00:00' 'Fri *-*-13' '*:0/7' '*:0..59/7' \
            '2027-02-29' '2026-04-31' '*-02-29' 'Mon..Fri 09,17:30' 'quarterly' \
            {Mon,Tue,Wed,Thu,Fri,Sat,Sun}' *-*~01..07 '{00,12,23}:30 \
            '*-'{01..12}'-'{01,28,29,30,31}' 08:15:00' \
            '*:0/'{1..59}; do
  expected=$(systemd-analyze calendar --iterations=5 \
    --base-time='2026-12-31 23:59:59 UTC' -- "$expr" | awk '
    /Normalized form:/ { sub(/^.*form: +/, ""); sub(/ +$/, ""); print "Normalized: " $0 }
    /Next elapse:|Iter\. #/ {
      sub(/^ *[^:]*: +/, "")
      if (++i == 1) printf "Next UTC: "
      print ($1 == "never" ? "[]" : $2 "T" $3 "Z")
    }')
  actual=$("$ms" calendar --from 2026-12-31T23:59:59Z --iterations 5 "$expr")
  diff -u <(echo "$expected") <(echo "$actual") || { echo "calendar: $expr"; exit 1; }
  calendars=$((calendars + 1))
done
for span in '1year' '1month' '1.23456789min' '2h30min' '20us' '9223372036854775807us' infinity {0,1,12,55,120}.{1,125,999}{s,min,h,d}; do
  expected=$(systemd-analyze timespan -- "$span" | awk '
    $1 == "us:" { us = $2 }
    $1 == "Human:" {
      sub(/^ *Human: +/, ""); sub(/ +$/, "")
      if ($0 == "infinity") us = "\"infinity\""
      printf "{\"microseconds\":%s,\"normalized\":\"%s\"}\n", us, $0
    }')
  actual=$("$ms" timespan --json "$span")
  diff -u <(echo "$expected") <(echo "$actual") || { echo "timespan: $span"; exit 1; }
  durations=$((durations + 1))
done
echo "$calendars calendars and $durations durations matched"
if [[ ${1:-} == --time-only ]]; then exit 0; fi

# Only the generated units are visible to the verifier. Do not install them.
dir=$(mktemp -d "$PWD/_build/reference.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
export SYSTEMD_UNIT_PATH="$dir"
base='[Unit]\nDefaultDependencies=no\n'
for name in demo.service demo@.service alt.service; do
  printf '%b[Service]\nExecStart=/bin/true\n' "$base" > "$dir/$name"
done

count=0
check_unit() {
  local type=$1 body=$2 rule=${3:-} message=${4:-}
  local file="$dir/demo.$type" ref=0 got=0
  printf '%b%b\n' "$base" "$body" > "$file"
  systemd-analyze verify --man=no "$file" > "$dir/verify.log" 2>&1 || ref=$?
  "$ms" audit --fail-on error "$file" "$dir/demo.service" "$dir/demo@.service" "$dir/alt.service" > "$dir/audit.log" || got=$?
  if [[ -z $rule && $ref == 0 && $got == 0 ]]; then
    :
  elif [[ -n $rule && $ref == 1 && $got == 1 ]] &&
       grep -Fq "$message" "$dir/verify.log" &&
       grep -Fq "error [$rule]" "$dir/audit.log"; then
    :
  else
    cat "$file" "$dir/verify.log" "$dir/audit.log" >&2
    echo "Expected ${rule:-success}, verify=$ref CLI=$got" >&2
    exit 1
  fi
  count=$((count+1))
}

check_unit socket '[Socket]\nListenStream=8080\nAccept=yes'
check_unit socket '[Socket]\nListenStream=/run/demo\nService=alt.service'
check_unit socket '[Socket]\nListenDatagram=127.0.0.1:53'
check_unit socket '[Socket]\nListenStream=80\nListenFIFO=' missing-socket-listener 'no Listen setting'
check_unit socket '[Socket]\nListenStream=80\nService=no.target' invalid-socket-target 'must be of type service'
check_unit socket '[Socket]\nListenStream=80\nService=' invalid-socket-target 'must be of type service'
check_unit socket '[Socket]\nListenStream=80\nAccept=yes\nService=alt.service' invalid-socket-target 'Explicit service configuration'
check_unit socket '[Socket]\nListenDatagram=53\nAccept=yes' incompatible-accept 'non-accepting'
check_unit socket '[Socket]\nListenStream=80\nAccept=yes\nMaxConnections=0' zero-max-connections 'too small'
check_unit socket '[Socket]\nListenFIFO=relative' relative-activation-path 'not absolute'
check_unit socket '[Socket]\nListenSequentialPacket=8080' invalid-sequential-packet 'Address family not supported'
for port in 1 010 0x50 65535 127.0.0.1:8080 '[::]:443' '[::1]:443' \
            '[::ffff:127.0.0.1]:80' '[0:0::]:0x50'; do
  check_unit socket "[Socket]\nListenStream=$port"
done
for port in 0 -1 65536 127.0.0.1:0; do
  check_unit socket "[Socket]\nListenStream=$port" invalid-listen-port 'parse address'
done
for host in '[:::]' '[1:2::3::4]' '[::12345]' '::1' '999.0.0.1'; do
  check_unit socket "[Socket]\nListenStream=$host:80" invalid-listen-address 'parse address'
done
check_unit socket '[Socket]\nListenSequentialPacket=@demo\nAccept=yes'
check_unit socket '[Socket]\nListenStream=[::]:443\nBindIPv6Only=ipv6-only'
check_unit socket '[Socket]\nListenStream=443\nBindIPv6Only=both\nReusePort=yes'
check_unit path '[Path]\nDirectoryNotEmpty=/var/spool/demo'
check_unit path '[Path]\nPathChanged=relative' relative-activation-path 'not absolute'
check_unit path '[Path]\nPathExists=/a\nDirectoryNotEmpty=' missing-path-watch 'lacks path setting'
check_unit timer '[Timer]\nOnBootSec=1min'
check_unit timer '[Timer]\nOnBootSec=1min\nOnCalendar=' missing-timer-trigger 'lacks value setting'
check_unit timer '[Timer]\nOnBootSec=1min\nUnit=alt.service\nUnit=demo.service'
grep -Fq 'Multiple units to trigger specified' "$dir/verify.log"
grep -Fq 'demo.timer -> alt.service' "$dir/audit.log"
grep -Fq '[ignored-activation-target]' "$dir/audit.log"
echo "$count unit checks matched"

# Overlays with the same basename compete by root within the name-specific group.
# An unexpected winner would add a second ExecStart and fail verification.
export SYSTEMD_UNIT_PATH="$dir/etc:$dir/lib"
mkdir -p "$dir"/{etc,lib}/{service.d,demo-.service.d,demo-job.service.d}
cp "$dir/demo.service" "$dir/lib/demo-job.service"
good='[Service]\nUser=worker\n'
bad='[Service]\nExecStart=/bin/true\n'
check_layer() {
  local winner=$1
  if ! systemd-analyze verify --man=no demo-job.service > "$dir/verify.log" 2>&1; then
    cat "$dir/verify.log" >&2
    exit 1
  fi
  "$ms" audit --layered --fail-on error "$dir/etc" "$dir/lib" > "$dir/audit.log"
  grep -Fq "demo-job.service  apply $dir/$winner/10.conf" "$dir/audit.log"
}
printf '%b' "$bad" > "$dir/etc/service.d/10.conf"
printf '%b' "$good" > "$dir/lib/demo-.service.d/10.conf"
check_layer lib/demo-.service.d
printf '%b' "$good" > "$dir/etc/demo-.service.d/10.conf"
printf '%b' "$bad" > "$dir/lib/demo-job.service.d/10.conf"
check_layer etc/demo-.service.d
printf '%b' "$bad" > "$dir/etc/demo-.service.d/10.conf"
printf '%b' "$good" > "$dir/etc/demo-job.service.d/10.conf"
check_layer etc/demo-job.service.d
echo "3 drop-in precedence checks matched"
