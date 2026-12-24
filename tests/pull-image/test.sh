#!/usr/bin/env bash
# Runs scripts/pull-image.sh with stub docker and sleep, which record how
# they are called. Run from anywhere; needs only bash.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The first FAILS pulls fail
mkdir "$work/bin"
cat > "$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
[ "$(grep -c ^docker "$CALLS")" -gt "$FAILS" ]
STUB
cat > "$work/bin/sleep" <<'STUB'
#!/usr/bin/env bash
echo "sleep $*" >> "$CALLS"
STUB
chmod +x "$work/bin/docker" "$work/bin/sleep"
export PATH="$work/bin:$PATH" CALLS="$work/calls"

failures=0
# expect FAILS STATUS CALL...: with that many failed pulls, the script exits
# with STATUS after exactly these calls; "pull" is short for the docker one
expect() {
  local fails=$1 want=$2 status=0
  shift 2
  : > "$CALLS"
  FAILS=$fails "$repo_root/scripts/pull-image.sh" texlive/texlive:latest \
    > "$work/out.log" 2>&1 || status=$?
  printf '%s\n' "$@" |
    sed 's|^pull$|docker pull --quiet texlive/texlive:latest|' > "$work/want"
  if [ "$status" != "$want" ] || ! diff "$work/want" "$CALLS"; then
    echo "FAIL: $fails failed pulls: exit $status, expected $want"
    cat "$work/out.log"
    failures=$((failures + 1))
  fi
}

expect 0 0 pull
expect 2 0 pull "sleep 10" pull "sleep 20" pull
expect 3 0 pull "sleep 10" pull "sleep 20" pull "sleep 40" pull
expect 9 1 pull "sleep 10" pull "sleep 20" pull "sleep 40" pull
if ! grep -q '^::error::' "$work/out.log"; then
  echo "FAIL: no error after the last attempt"
  failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "pull-image.sh: all checks passed"
