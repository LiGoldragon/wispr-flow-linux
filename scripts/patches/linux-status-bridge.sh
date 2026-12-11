#!/usr/bin/env bash
# Add the Linux-only, app-owned Wispr status/control bridge to the audited
# Electron main bundle. Every anchor is exact and counted: an upstream bundle
# drift is a packaging failure, never a silent partial integration.
set -uo pipefail

BUNDLE="${1:-}"
[[ -n "$BUNDLE" && -f "$BUNDLE" ]] || { echo "ERROR: main bundle required" >&2; exit 1; }
MARKER="WISPR_LINUX_STATUS_BRIDGE"
if grep -q "$MARKER" "$BUNDLE"; then
  grep -q 'WISPR_LINUX_STATUS_LIFECYCLE' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_BOOTSTRAP' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_PUBLICATION' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_MODE_PUBLICATION' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_MODE_PUBLICATION_BEGIN' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_MODE_PUBLICATION_END' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_CONTROL' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_CONTROL_BEGIN' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_CONTROL_END' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_CONTROL_BOOTSTRAP' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_METER_MAIN' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_WINDOW_SUPPRESSED' "$BUNDLE" \
    && grep -q 'WISPR_LINUX_STATUS_DICTATION_RESHOW_SUPPRESSED' "$BUNDLE" \
    && grep -qF 'if("linux"===process.platform)return;/*WISPR_LINUX_STATUS_DICTATION_RESHOW_SUPPRESSED*/const t=' "$BUNDLE" \
    && grep -qF 'globalThis.__wisprStatusBridge?.publish(globalThis.__wisprStatusSnapshot(e))' "$BUNDLE" \
    && grep -qE '__wisprStatusSnapshot\([A-Za-z_$][A-Za-z0-9_$]*\.ZZ\.status\)\)/\*WISPR_LINUX_STATUS_MODE_PUBLICATION_END' "$BUNDLE" \
    && grep -qF 'globalThis.__wisprStatusToggleHandsFree=async()=>' "$BUNDLE" \
    && grep -qF 'globalThis.__wisprStatusBridge?.setToggleHandsFree(globalThis.__wisprStatusToggleHandsFree)' "$BUNDLE" \
    && grep -qE 'await\(0,[A-Za-z_$][A-Za-z0-9_$]*\.Qw\)\([A-Za-z_$][A-Za-z0-9_$]*\.SB\.Deeplink\)' "$BUNDLE" \
    && grep -qE 'await\(0,[A-Za-z_$][A-Za-z0-9_$]*\.US\)\([A-Za-z_$][A-Za-z0-9_$]*\.SB\.Deeplink,"deeplink"\)' "$BUNDLE" \
    && grep -qE '"linux"!==process\.platform&&[A-Za-z_$][A-Za-z0-9_$]*\.showInactive\(\)' "$BUNDLE" \
    && node --check "$BUNDLE" \
    && { echo "Already patched ($MARKER)"; exit 0; }
  echo 'ERROR: partial status bridge marker set' >&2
  exit 1
fi
BEFORE="$BUNDLE.status-bridge-before"
cp -p "$BUNDLE" "$BEFORE" || exit 1

python3 - "$BUNDLE" "$MARKER" <<'PY'
import io, re, sys
path, marker = sys.argv[1:]
with io.open(path, encoding="utf-8", errors="surrogateescape") as f: data = f.read()

# Wispr Flow 1.6.1337 bundles the whole application into one webpack module
# (28341 in that build) and keeps the dictation status in other modules.  The
# local aliases of the electron module, the logger, the dictation-state module
# and the status enum are minified per release, so each is read back out of
# an anchor on developer strings and property names that survive minification
# (.ZZ the state singleton, ._W the status enum, .SB the action sources, .Qw
# and .US the start and stop of dictation).  Every anchor is counted: zero or
# two matches is a packaging failure for re-audit, never a partial patch.
IDENT = r'[\w$]+'

def only(pattern, label, flags=0):
    matches = list(re.finditer(pattern, data, flags))
    if len(matches) != 1:
        raise SystemExit(f"ERROR: expected one {label} anchor, found {len(matches)}.")
    return matches[0]

def require_aliases(label, *aliases):
    # The inserted code declares its own e, t and n; an alias with one of
    # those names would be shadowed.
    for alias in aliases:
        if alias in ("e", "t", "n"):
            raise SystemExit(f"ERROR: {label} alias {alias!r} would be shadowed by inserted code.")

# --- 1. The real hands-free start/stop path: the Start hands-free deeplink
# handler.  Its state alias, status-enum alias, dictation-control alias and
# logger are the ones the control hook and the bootstrap use.
hands_free = only(
    r'const (?P<fn>' + IDENT + r')=\(\)=>\{try\{const e=(?P<st>' + IDENT + r')\.ZZ\.status;'
    r'(?P<log>' + IDENT + r')\(\)\.info\(`Start hands-free deeplink received\. Status: \$\{e\}`\),'
    r'e===(?P<k>' + IDENT + r')\._W\.Idle\|\|e===(?P=k)\._W\.Dismissed\?'
    r'\((?P=log)\(\)\.info\("Starting hands-free mode via deeplink"\),'
    r'\(0,(?P<w>' + IDENT + r')\.Qw\)\((?P=k)\.SB\.Deeplink\)',
    "actual hands-free action")
ST, K, W = hands_free.group("st"), hands_free.group("k"), hands_free.group("w")
require_aliases("hands-free action", ST, K, W)
stop_call = r'\(0,' + re.escape(W) + r'\.US\)\(' + re.escape(K) + r'\.SB\.Deeplink,"deeplink"\)'
if len(re.findall(stop_call, data)) != 1:
    raise SystemExit("ERROR: expected one hands-free stop call anchor.")

# --- 2. Electron readiness: the unconditional startup that starts the bridge.
startup = only(
    r'(?P<app>' + IDENT + r')\.app\.whenReady\(\)\.then\(\(\)=>\(async\(\)=>\{\}\)\(\)\)'
    r'\.catch\(e=>\{(?P<log>' + IDENT + r')\(\)\.warn\("Local dev auto sign-in failed",'
    r'\{customAttributes:\{error:String\(e\)\}\}\)\}\)',
    "unconditional Electron main startup")
APP, LOG = startup.group("app"), startup.group("log")
require_aliases("startup", APP, LOG)
# The startup and the hands-free action must be in one webpack module, or ST
# would not be in scope at the startup.
low, high = sorted((startup.start(), hands_free.start()))
if re.search(r'[},]\d+\((?:e|e,t|e,t,n)\)\{"use strict"', data[low:high]):
    raise SystemExit("ERROR: startup and hands-free action are in different modules.")

def bridge_publish(arg):
    return 'globalThis.__wisprStatusBridge?.publish(globalThis.__wisprStatusSnapshot(' + arg + '))'

# --- 3. Rewrites are applied from the highest offset to the lowest so every
# match offset stays valid.
edits = []   # (start, end, replacement)

# 3a. Dictation status lifecycle marker at the status-transition function.
lifecycle = only(
    r'(?P<head>' + IDENT + r'=\(e,t=!0,n=\{\}\)=>\{)'
    r'(?=if\(' + IDENT + r'\.' + IDENT + r'\.prefs\?\.activeDictationSession&&)',
    "authoritative status setter")
edits.append((lifecycle.end(), lifecycle.end(), '/*WISPR_LINUX_STATUS_LIFECYCLE*/'))

# 3b. Bootstrap at Electron readiness.
bootstrap = (r"""@APP@.app.whenReady().then(()=>{if("linux"===process.platform)try{globalThis.__wisprStatusSnapshot??=(e=>{const t=String(e).toLowerCase(),n="idle"===t||"dismissed"===t?"idle":"initializing"===t||"listening"===t?"recording":"stopping"===t||"processing"===t||"retrying"===t?"transcribing":"error"===t?"error":"error";return{state:n,hands_free:!!@ST@.ZZ.isLocked,..."error"===n&&"error"!==t?{error:"unknown_lifecycle_state"}:{}}}),globalThis.__wisprStatusBridge??=require(require("path").resolve(process.resourcesPath,"wispr-status-bridge.cjs")).startStatusBridge({snapshot:()=>globalThis.__wisprStatusSnapshot(@ST@.ZZ.status)}),globalThis.__wisprStatusToggleHandsFree&&globalThis.__wisprStatusBridge?.setToggleHandsFree(globalThis.__wisprStatusToggleHandsFree)/*WISPR_LINUX_STATUS_CONTROL_BOOTSTRAP*/,/*WISPR_LINUX_STATUS_METER_MAIN_BEGIN*/globalThis.__wisprStatusMeterMessage??=(t=>{if(!t||"wispr-flow-status-meter-v2"!==t.type||"boolean"!=typeof t.capture)return!1;if(t.capture){const e=Number(t.rms);return!Number.isFinite(e)||e<0||e>1?!1:globalThis.__wisprStatusBridge?.publishMeter({capture:"available",rms:e})}return void 0!==t.rms?!1:globalThis.__wisprStatusBridge?.publishMeter({capture:"unavailable"})})/*WISPR_LINUX_STATUS_METER_MAIN_END*/,require("electron").ipcMain.on("wispr-flow-status-meter-v2",(e,t)=>{globalThis.__wisprStatusMeterMessage(t)})/*WISPR_LINUX_STATUS_METER_MAIN*/}catch(e){@LOG@().error("Wispr status bridge startup failed",{customAttributes:{component:"status_bridge"}})}}).catch(e=>{@LOG@().warn("Local dev auto sign-in failed",{customAttributes:{error:String(e)}})})/*WISPR_LINUX_STATUS_BRIDGE WISPR_LINUX_STATUS_BOOTSTRAP*/"""
    .replace("@APP@", APP).replace("@LOG@", LOG).replace("@ST@", ST))
edits.append((startup.start(), startup.end(), bootstrap))

# 3c. Control hook, registered before the deeplink handler so the application
# reaches it before Electron readiness; the bootstrap hands it to the bridge.
control_hook = (r"""/*WISPR_LINUX_STATUS_CONTROL_BEGIN*/globalThis.__wisprStatusToggleHandsFree=async()=>{const e=@ST@.ZZ.status;if(e===@K@._W.Idle||e===@K@._W.Dismissed)return await(0,@W@.Qw)(@K@.SB.Deeplink),{hands_free:!0};if(e===@K@._W.Listening&&@ST@.ZZ.isLocked)return await(0,@W@.US)(@K@.SB.Deeplink,"deeplink"),{hands_free:!1};return{ok:!1,error:"not_toggleable"}},globalThis.__wisprStatusBridge?.setToggleHandsFree(globalThis.__wisprStatusToggleHandsFree);/*WISPR_LINUX_STATUS_CONTROL_END*//*WISPR_LINUX_STATUS_CONTROL*/"""
    .replace("@ST@", ST).replace("@K@", K).replace("@W@", W))
edits.append((hands_free.start(), hands_free.start(), control_hook))

# 3d. State publication in the status-transition function.
assignment = only(
    r'const ' + IDENT + r'=(?P<st>' + IDENT + r')\.ZZ\.status;(?P=st)\.ZZ\.status=e,'
    r'e===(?P<k>' + IDENT + r')\._W\.Dismissed&&\((?P=st)\.ZZ\.wasDismissed=!0\),'
    r'(?P=st)\.ZZ\.statusLastUpdatedTime=Date\.now\(\);',
    "status publication")
SK = assignment.group("k")
require_aliases("status publication", assignment.group("st"), SK)
publication = (
    ',e!==' + SK + '._W.Listening&&e!==' + SK + '._W.Initializing'
    '&&globalThis.__wisprStatusBridge?.publishMeter({capture:"unavailable"}),'
    + bridge_publish('e') + '/*WISPR_LINUX_STATUS_PUBLICATION*/;')
edits.append((assignment.end() - 1, assignment.end(), publication))

# 3e. Hands-free lock publication in the one lock setter.
lock = only(
    r'(?P<st>' + IDENT + r')\.ZZ\.isLocked!==e&&\((?P=st)\.ZZ\.isLocked=e,'
    r'(?=function\(\)\{for\(const e of )',
    "authoritative hands-free lock mutator")
require_aliases("lock mutator", lock.group("st"))
edits.append((lock.end(), lock.end(),
    '/*WISPR_LINUX_STATUS_MODE_PUBLICATION_BEGIN*/'
    + bridge_publish(lock.group("st") + '.ZZ.status')
    + '/*WISPR_LINUX_STATUS_MODE_PUBLICATION_END*//*WISPR_LINUX_STATUS_MODE_PUBLICATION*/,'))

# 3f. The ordinary status-window show does not run on Linux.
status_show = only(
    r'(?P<pre>(?P<p>' + IDENT + r')\.H8&&!' + IDENT + r'&&' + IDENT + r'\.setEnabled\(!0\),)'
    r'(?P<win>' + IDENT + r')\.showInactive\(\)(?P<post>,(?P=p)\.H8&&)',
    "status-window show")
edits.append((status_show.start(), status_show.end(),
    status_show.group("pre") + '"linux"!==process.platform&&' + status_show.group("win")
    + '.showInactive()' + status_show.group("post") + '/*WISPR_LINUX_STATUS_WINDOW_SUPPRESSED*/'))

# 3g. A dictation cannot re-show the Status window on Linux.
dictation_reshow = only(
    r'(?P<head>' + IDENT + r'=\(e=' + IDENT + r'\.H8\)=>\{)'
    r'(?=const t=' + IDENT + r'\.RA\.statusWindow;'
    r'if\(!t\|\|t\.isDestroyed\(\)\)return ' + IDENT + r'\(\)\.error\('
    r'"Status window is not available or destroyed\. Recreating\."\))',
    "dictation status-window recovery")
edits.append((dictation_reshow.end(), dictation_reshow.end(),
    'if("linux"===process.platform)return;/*WISPR_LINUX_STATUS_DICTATION_RESHOW_SUPPRESSED*/'))

for start, end, replacement in sorted(edits, key=lambda edit: edit[0], reverse=True):
    data = data[:start] + replacement + data[end:]

with io.open(path, "w", encoding="utf-8", errors="surrogateescape") as f: f.write(data)
PY

if ! grep -q "$MARKER" "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_LIFECYCLE' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_BOOTSTRAP' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_PUBLICATION' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_MODE_PUBLICATION' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_MODE_PUBLICATION_BEGIN' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_MODE_PUBLICATION_END' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_CONTROL' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_CONTROL_BEGIN' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_CONTROL_END' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_CONTROL_BOOTSTRAP' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_METER_MAIN' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_WINDOW_SUPPRESSED' "$BUNDLE" \
  || ! grep -q 'WISPR_LINUX_STATUS_DICTATION_RESHOW_SUPPRESSED' "$BUNDLE"; then
  cp -p "$BEFORE" "$BUNDLE"
  rm -f "$BEFORE"
  echo "ERROR: bridge marker missing" >&2
  exit 1
fi
if ! node --check "$BUNDLE"; then
  cp -p "$BEFORE" "$BUNDLE"
  rm -f "$BEFORE"
  exit 1
fi
rm -f "$BEFORE"
echo "Patched Linux authoritative status bridge and suppressed Status window."
