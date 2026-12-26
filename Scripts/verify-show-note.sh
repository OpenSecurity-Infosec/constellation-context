#!/usr/bin/env bash
# Checks the real `show_note` from outside the app: contextctl's MCP server,
# macOS `open`, and a launched app, with Context closed and with it running.
#
# Runs on cortex02 only, on a throwaway copy that Scripts/verify-show-note.py
# gives its own bundle id, link scheme, vault, settings and clipboard. Your
# Context, its notes and its links are not used on either Mac.
#
#   ./Scripts/verify-show-note.sh           build and check
#   ./Scripts/verify-show-note.sh --servitor <test-checkout>   also run Servitor's bridge test
#       <test-checkout> is a directory name under ~/t3-offload on cortex02
#   ./Scripts/verify-show-note.sh --clean   take the copy away again
#
# Ends with 0 when everything passed, 1 when a check failed, 2 when all that
# could be checked passed but the test Mac's screen is locked (then nothing
# can be said about which app has the keyboard), 75 when its CI is busy.
set -euo pipefail
cd "$(dirname "$0")/.."

host=cortex02.local
if [[ "$(hostname -s)" == "${host%%.*}" ]]; then
  echo "verify-show-note.sh: start this from another Mac; it copies itself to $host" >&2
  exit 64
fi
if (( $# )) && ! [[ $# == 1 && "$1" == --clean ]] && ! [[ $# == 2 && "$1" == --servitor && "$2" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]+$ ]]; then
  echo "usage: verify-show-note.sh [--clean | --servitor <test-checkout>]" >&2
  exit 64
fi
# The same two locks as test.sh.
if [[ -z "${CONTEXT_TEST_LANE:-}" ]]; then
  locks="$HOME/.cache/cortex-run"
  mkdir -p "$locks"
  export CONTEXT_TEST_LANE=1
  while :; do
    for lane in heavy heavy-1; do
      status=0
      # 75 also means that the lane is taken, so the script says 74 for it.
      lockf -ks -t 0 "$locks/$lane" "$PWD/Scripts/verify-show-note.sh" "$@" || status=$?
      [[ $status != 74 ]] || exit 75
      [[ $status == 75 ]] || exit "$status"
    done
    sleep 3
  done
fi

ssh=(ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=20 -o ServerAliveCountMax=9)
identity="$PWD"
if [[ "${1:-}" == --servitor ]]; then identity="$PWD/servitor"; fi
id="$(printf %s "$identity" | shasum | cut -c1-8)"
folder="t3-offload/verify-show-note-$id"
"${ssh[@]}" "$host" "mkdir -p $folder/src"
# The app's sources only; .build stays there between runs.
rsync -a --delete -e "${ssh[*]}" --exclude .git --exclude '.build*' --exclude '.env*' \
  --filter ':- .gitignore' ./ "$host:$folder/src/"
status=0
"${ssh[@]}" "$host" "cd $folder && exec nice -n 5 python3 -u src/Scripts/verify-show-note.py $id $*" </dev/null || status=$?
[[ $status != 75 ]] || status=74
exit "$status"
