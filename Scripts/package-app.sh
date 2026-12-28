#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Library/Developer/CommandLineTools ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
config="${1:-debug}"
# One product per call: SwiftPM takes a single --product.
swift build -c "$config" --product Context >&2
swift build -c "$config" --product contextctl >&2
swift build -c "$config" --product context-reader >&2
bin="$root/.build/${config}/Context"
if [[ ! -x "$bin" ]]; then
  bin="$(find .build -path "*${config}/Context" -type f -perm -111 ! -path "*.app/*" | head -n 1)"
fi
if [[ -z "${bin:-}" || ! -x "${bin:-}" ]]; then
  echo "Context binary not found" >&2
  exit 1
fi
ctl="$root/.build/${config}/contextctl"
if [[ ! -x "$ctl" ]]; then
  ctl="$(find .build -path "*${config}/contextctl" -type f -perm -111 ! -path "*.app/*" | head -n 1)"
fi
if [[ -z "${ctl:-}" || ! -x "${ctl:-}" ]]; then
  echo "contextctl binary not found" >&2
  exit 1
fi
reader="$root/.build/${config}/context-reader"
if [[ ! -x "$reader" ]]; then
  reader="$(find .build -path "*${config}/context-reader" -type f -perm -111 ! -path "*.app/*" | head -n 1)"
fi
if [[ -z "${reader:-}" || ! -x "${reader:-}" ]]; then
  echo "context-reader binary not found" >&2
  exit 1
fi
app="$root/.build/Context.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Context"
cp "$ctl" "$app/Contents/Helpers/contextctl"
cp "$reader" "$app/Contents/Helpers/context-reader"
cp Apps/Context/Info.plist "$app/Contents/Info.plist"
cp Apps/Context/Resources/Context.icns "$app/Contents/Resources/Context.icns"
cp Apps/Context/Resources/ServitorTools.json "$app/Contents/Resources/ServitorTools.json"
cp THIRD-PARTY-NOTICES.md "$app/Contents/Resources/THIRD-PARTY-NOTICES.md"
rev="$(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo dev)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $rev" "$app/Contents/Info.plist" >/dev/null
build_date="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
subject="$(git -C "$root" log -1 --format=%s 2>/dev/null || true)"
plutil -replace ContextBuildDate -string "$build_date" "$app/Contents/Info.plist"
plutil -replace ContextCommitSubject -string "$subject" "$app/Contents/Info.plist"
printf '%s\n' "$rev" > "$app/Contents/Resources/ContextRevision"
chmod +x "$app/Contents/MacOS/Context" "$app/Contents/Helpers/contextctl" "$app/Contents/Helpers/context-reader"
xattr -cr "$app" >/dev/null 2>&1 || true
# Sign the helpers before the app that contains it.
codesign --force --sign - --identifier app.constellation.Context.contextctl --timestamp=none "$app/Contents/Helpers/contextctl" >&2 || true
codesign --force --sign - --identifier app.constellation.Context.context-reader --timestamp=none "$app/Contents/Helpers/context-reader" >&2 || true
codesign --force --sign - --identifier app.constellation.Context --timestamp=none "$app" >&2 || true
codesign --verify --deep --strict "$app" >&2
if [[ "${CONTEXT_PACKAGE_ONLY:-0}" == "1" ]]; then
  # Packaging only: leave the built app in .build and install nothing.
  printf '%s\n' "$app"
  exit 0
fi
dest="/Applications/Context.app"
rm -rf "$dest"
ditto "$app" "$dest"
xattr -cr "$dest" >/dev/null 2>&1 || true
codesign --force --sign - --identifier app.constellation.Context --timestamp=none "$dest" >&2 || true
printf '%s\n' "$dest"
