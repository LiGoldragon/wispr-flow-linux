#!/usr/bin/env bash
#===============================================================================
# linux-single-instance.sh -- make a second Wispr Flow launch on Linux stop at
# the single-instance check instead of starting a second app.
#
# The main bundle takes the Electron single-instance lock in its entry closure,
# before the application module is required, and exits a losing launch there.
# Wispr Flow 1.6.1337:
#
#   e.app.requestSingleInstanceLock()||(n().warn("App is already running, exiting"),process.exit(0)),s(28341)
#
# Until 1.6.774 the same check was `return n().warn("App is already running,
# quitting"),void e.app.quit()`: a return from the enclosing startup closure
# followed by an asynchronous app.quit(), so the losing instance went on to
# open the SQLite database, run migrations and claim the status-bridge socket,
# and on Linux died in a node-addon-api fatal (SIGABRT, exit 134).  This patch
# first replaced that quit with app.exit(0).
#
# 1.6.1337 exits at the lock check itself, and the application module (s(28341))
# is only required after it, so the vendor now gives the behaviour this patch
# was written for.  The patch stays as a fail-closed witness of that shape and
# keeps the Linux exit call the fork has always used: app.exit(0) ends the
# process before the main message loop runs.  Other platforms keep the vendor's
# process.exit(0).  If the vendor changes the guard again the anchor stops
# matching and the build fails for a re-audit, never a silent partial change.
#
# requestSingleInstanceLock() has already handed this launch's argv to the
# running instance (its second-instance event), so nothing is left to do.
#
# Anchor: the developer string "App is already running, exiting" (unique)
# together with the requestSingleInstanceLock() guard; the minified app and
# logger names are read back out of the match.
#
# Usage: linux-single-instance.sh <path-to-.webpack/main/index.js>
#===============================================================================
set -uo pipefail

BUNDLE="${1:-}"
[[ -n "$BUNDLE" && -f "$BUNDLE" ]] || { echo "ERROR: main bundle required" >&2; exit 1; }
MARKER="WISPR_LINUX_SINGLE_INSTANCE_EXIT"
if grep -q "$MARKER" "$BUNDLE"; then
  grep -qF ".app.exit(0):process.exit(0))/*$MARKER*/" "$BUNDLE" \
    && node --check "$BUNDLE" \
    && { echo "Already patched ($MARKER)"; exit 0; }
  echo 'ERROR: partial single-instance marker set' >&2
  exit 1
fi
BEFORE="$BUNDLE.single-instance-before"
cp -p "$BUNDLE" "$BEFORE" || exit 1

python3 - "$BUNDLE" "$MARKER" <<'PY'
import io, re, sys
path, marker = sys.argv[1:]
with io.open(path, encoding="utf-8", errors="surrogateescape") as f: data = f.read()

guard = re.compile(
    r'(?P<head>(?P<app>[\w$]+)\.app\.requestSingleInstanceLock\(\)\|\|'
    r'\((?P<log>[\w$]+\(\)\.warn\("App is already running, exiting"\)),)'
    r'process\.exit\(0\)\)'
)
matches = list(guard.finditer(data))
if len(matches) != 1:
    raise SystemExit(
        "ERROR: expected one single-instance exit guard, "
        f"found {len(matches)}."
    )
data = guard.sub(
    lambda m: m.group("head")
    + '"linux"===process.platform?' + m.group("app") + '.app.exit(0):process.exit(0))'
    + '/*' + marker + '*/',
    data,
    count=1,
)
with io.open(path, "w", encoding="utf-8", errors="surrogateescape") as f: f.write(data)
PY
status=$?

if [[ $status -ne 0 ]] \
  || ! grep -q "$MARKER" "$BUNDLE" \
  || ! grep -qF ".app.exit(0):process.exit(0))/*$MARKER*/" "$BUNDLE" \
  || ! node --check "$BUNDLE"; then
  cp -p "$BEFORE" "$BUNDLE"
  rm -f "$BEFORE"
  echo 'ERROR: single-instance exit patch failed; original bundle restored' >&2
  exit 1
fi
rm -f "$BEFORE"
echo "OK: second launch exits at the single-instance check on Linux ($MARKER)"
