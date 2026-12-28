#!/usr/bin/env bash
#
# Run `rosicler-vm`'s tests under miri, or one shard of them.
#
#   scripts/miri.sh          every test
#   scripts/miri.sh 2 4      the second of four shards
#
# `cargo miri` starts a test program by running the compiler's front end over
# the crate again, and for `rosicler-vm`'s own unit tests that is 40-80s on a CI
# runner before the first test begins. A process per test, which is what
# nextest does, spent about 70% of the suite's time there. So the unit tests
# are dealt out, round-robin, to one process per core, each running its share
# one after another as `cargo test` would. The integration tests are small
# crates that start quickly, and nextest runs those.
#
# Every test runs in exactly one shard: the shards split one list, and a shard
# fails unless its processes report as many tests as they were given.
# nextest does not run doctests, so the first shard runs them.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

shard="${1:-1}"
shards="${2:-1}"
if ! [[ "$shard" =~ ^[1-9][0-9]*$ && "$shards" =~ ^[1-9][0-9]*$ ]] || ((shard > shards)); then
  echo "usage: scripts/miri.sh [SHARD SHARDS]" >&2
  exit 2
fi
jobs="${MIRI_JOBS:-$(getconf _NPROCESSORS_ONLN)}"

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

# Built first, so that nothing below waits for another's build.
cargo miri test -p rosicler-vm --lib --tests --no-run

names=("integration")
cargo miri nextest run -p rosicler-vm --test '*' --partition "count:$shard/$shards" \
  > "$logs/integration" 2>&1 &
pids=($!)
counts=(0)
if ((shard == 1)); then
  cargo miri test -p rosicler-vm --doc > "$logs/doctests" 2>&1 &
  names+=("doctests") pids+=($!) counts+=(0)
fi

cargo miri test --quiet -p rosicler-vm --lib -- --list --format terse > "$logs/list"
tests=()
while IFS= read -r line; do
  [[ "$line" == *": test" ]] && tests+=("${line%: test}")
done < "$logs/list"
if ((${#tests[@]} == 0)); then
  echo "miri.sh: rosicler-vm lists no unit tests" >&2
  exit 1
fi

for ((job = 0; job < jobs; job++)); do
  batch=()
  for ((at = shard - 1 + job * shards; at < ${#tests[@]}; at += shards * jobs)); do
    batch+=("${tests[at]}")
  done
  # No names would be no filter: every test.
  ((${#batch[@]} == 0)) && continue
  cargo miri test -p rosicler-vm --lib -- --exact "${batch[@]}" > "$logs/unit-$job" 2>&1 &
  names+=("unit-$job") pids+=($!) counts+=("${#batch[@]}")
done

failed=0 all_passed=0 all_ignored=0
for index in "${!pids[@]}"; do
  name="${names[index]}"
  status=0
  wait "${pids[index]}" || status=$?
  echo "::group::$name (exit $status)"
  cat "$logs/$name"
  echo "::endgroup::"
  if ((status != 0)); then
    echo "::error::miri: $name failed (exit $status)"
    failed=1
  elif ((counts[index] != 0)); then
    passed=0 ignored=0
    read -r passed ignored < <(sed -nE \
      's/^test result: ok\. ([0-9]+) passed; 0 failed; ([0-9]+) ignored;.*/\1 \2/p' "$logs/$name") || true
    if ((passed + ignored != counts[index])); then
      echo "::error::miri: $name was given ${counts[index]} tests and reported $((passed + ignored))"
      failed=1
    fi
    all_passed=$((all_passed + passed)) all_ignored=$((all_ignored + ignored))
  fi
done
echo "miri: shard $shard/$shards ran $all_passed unit tests, $all_ignored more ignored, of ${#tests[@]}"
exit "$failed"
