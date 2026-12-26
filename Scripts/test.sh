#!/usr/bin/env bash
# Runs the tests on cortex02, the Mac kept for testing, so they never disturb
# the one you are working on. Extra arguments go to `swift test`, e.g.
# `./Scripts/test.sh --filter EditorTypingTests`.
#
# CONTEXT_TEST_HERE=1   run on this Mac (needs Apple silicon, or a live key)
# CONTEXT_TEST_HOST     another test machine (default cortex02.local)
# Other CONTEXT_ settings go along, but a file or folder they name must exist
# there. Pictures (CONTEXT_BOARD_DIR and the like) are copied back.
set -euo pipefail
cd "$(dirname "$0")/.."

host="${CONTEXT_TEST_HOST:-cortex02.local}"
if [[ "${CONTEXT_TEST_HERE:-}" != 1 && "$(hostname -s)" != "${host%%.*}" ]]; then
  if [[ -n "${CONTEXT_LIVE_AI_KEY:-}" ]]; then
    echo "test.sh: keys are not sent to $host; use CONTEXT_TEST_HERE=1 for the live test" >&2
    exit 64
  fi
  # Two large jobs at a time. cortex-run holds the same locks.
  if [[ -z "${CONTEXT_TEST_LANE:-}" ]]; then
    locks="$HOME/.cache/cortex-run"
    mkdir -p "$locks"
    export CONTEXT_TEST_LANE=1
    while :; do
      for lane in heavy heavy-1; do
        status=0
        lockf -ks -t 0 "$locks/$lane" "$PWD/Scripts/test.sh" "$@" || status=$?
        [[ $status == 75 ]] || exit "$status"  # 75: another job has this lane
      done
      sleep 3
    done
  fi
  ssh=(ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=20 -o ServerAliveCountMax=9)
  folder="t3-offload/context-$(printf %s "$PWD" | shasum | cut -c1-8)"
  if ! "${ssh[@]}" "$host" "mkdir -p $folder"; then
    echo "test.sh: cannot reach $host. CONTEXT_TEST_HERE=1 runs the tests on this Mac." >&2
    exit 69
  fi
  # .build stays there between runs, so only the first compile is slow.
  rsync -a --delete -e "${ssh[*]}" --exclude .git --exclude '.build*' --exclude '.env*' \
    --filter ':- .gitignore' ./ "$host:$folder/"
  run="cd $folder && CI=1"
  # The tests' own settings go along. Picture folders are made there instead.
  pictures=()
  for name in $(compgen -e | grep '^CONTEXT_' || true); do
    case "$name" in
      CONTEXT_TEST_* | CONTEXT_LIVE_AI_KEY) ;;
      CONTEXT_BOARD_DIR | CONTEXT_SNAPSHOT_DIR | CONTEXT_FINDER_PICTURES)
        [[ -n "${!name}" ]] || continue
        pictures+=("$name")
        "${ssh[@]}" "$host" "rm -rf $folder/.build/$name && mkdir -p $folder/.build/$name"
        run+=" $name=\$PWD/.build/$name" ;;
      *) run+=" $name=$(printf %q "${!name}")" ;;
    esac
  done
  run+=" CONTEXT_TEST_HERE=1 nice -n 5 ./Scripts/test.sh"
  if (( $# )); then run+="$(printf ' %q' "$@")"; fi
  status=0
  "${ssh[@]}" "$host" "$run" </dev/null || status=$?
  for name in ${pictures[@]+"${pictures[@]}"}; do
    mkdir -p "${!name}"
    rsync -a -e "${ssh[*]}" "$host:$folder/.build/$name/" "${!name}/"
  done
  [[ $status != 75 ]] || status=1
  exit "$status"
fi

# On the test machine, or here when asked. With Command Line Tools only, SwiftPM
# can't find the Testing module, so point it at the CLT frameworks.
flags=()
dev="$(xcode-select -p 2>/dev/null || true)"
if [[ "$dev" == *CommandLineTools* ]]; then
  clt="$dev/Library/Developer"
  export DYLD_LIBRARY_PATH="$clt/usr/lib:$clt/Frameworks${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
  flags=(
    -Xswiftc -F -Xswiftc "$clt/Frameworks"
    -Xlinker -F"$clt/Frameworks"
    -Xlinker -rpath -Xlinker "$clt/usr/lib"
    -Xlinker -rpath -Xlinker "$clt/Frameworks"
  )
fi
# All suites: in several processes, minutes instead of over an hour.
if (( $# == 0 )); then
  exec python3 -u Scripts/test-shards.py -- ${flags[@]+"${flags[@]}"}
fi
exec swift test ${flags[@]+"${flags[@]}"} "$@"
