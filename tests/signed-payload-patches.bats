#!/usr/bin/env bats

@test "signed 1.6.1337 payload accepts complete Linux patch suite" {
	[[ -n ${WISPR_FLOW_AUDIT_APP:-} && -f "$WISPR_FLOW_AUDIT_APP/.webpack/main/index.js" ]] || skip 'set WISPR_FLOW_AUDIT_APP to verified extracted 1.6.1337 app'
	local copy="$BATS_TEST_TMPDIR/app"
	cp -a "$WISPR_FLOW_AUDIT_APP" "$copy"
	local main="$copy/.webpack/main/index.js"
	[[ ! -f "$WISPR_FLOW_AUDIT_APP/.webpack/main/index.js.orig" ]] \
		|| cp "$WISPR_FLOW_AUDIT_APP/.webpack/main/index.js.orig" "$main"
	for patch in helper-resolver.sh mac-gates.sh helper-env.sh linux-window-frame.sh linux-hub-viewport.sh linux-deeplink.sh linux-single-instance.sh linux-status-bridge.sh; do
		bash "$BATS_TEST_DIRNAME/../scripts/patches/$patch" "$main"
	done
	for renderer in "$copy"/.webpack/renderer/*/index.js; do
		[[ -f $renderer ]] && grep -qF 'platform?.isWindows' "$renderer" && bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-renderer-treat-as-windows.sh" "$renderer"
	done
	bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-renderer-chrome.sh" "$copy/.webpack/renderer/hub/index.js"
	bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-status-meter-worklet.sh" "$copy/.webpack/renderer/dist/recorderWorklet.js"
	bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-status-meter-renderer.sh" "$copy/.webpack/renderer/hub/index.js"
	node --check "$main"
	node --check "$copy/.webpack/renderer/dist/recorderWorklet.js"
	node --check "$copy/.webpack/renderer/hub/index.js"
	bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-status-bridge.sh" "$main"
}

@test "fixture control hook covers the state matrix and lock publication splice" {
	local fixture="$BATS_TEST_TMPDIR/status-control.js"
	local driver="$BATS_TEST_TMPDIR/run-status-control.js"
	cat > "$fixture" <<'JS'
let Ue;
Ue=(e,t=!0,n={})=>{if(ae.RA.prefs?.activeDictationSession&&I.KB.includes(e)){}};
r.app.whenReady().then(()=>(async()=>{})()).catch(e=>{s().warn("Local dev auto sign-in failed",{customAttributes:{error:String(e)}})});
function publishStatus(e){const i=A.ZZ.status;A.ZZ.status=e,e===I._W.Dismissed&&(A.ZZ.wasDismissed=!0),A.ZZ.statusLastUpdatedTime=Date.now();}
const listeners=new Set;
globalThis.setLocked=e=>{L.ZZ.isLocked!==e&&(L.ZZ.isLocked=e,function(){for(const e of listeners)try{e()}catch(e){}}())};
const se=()=>{try{const e=q.ZZ.status;s().info(`Start hands-free deeplink received. Status: ${e}`),e===a._W.Idle||e===a._W.Dismissed?(s().info("Starting hands-free mode via deeplink"),(0,W.Qw)(a.SB.Deeplink)):s().warn("ignored")}catch(e){}},oe=()=>{(0,W.US)(a.SB.Deeplink,"deeplink")};
const ordinaryStatusShow=()=>{M.H8&&!ne&&Q.setEnabled(!0),e.showInactive(),M.H8&&noop()};
globalThis.recover=lt=(e=M.H8)=>{const t=ie.RA.statusWindow;if(!t||t.isDestroyed())return s().error("Status window is not available or destroyed. Recreating.");t.showInactive()};
JS
	cat > "$driver" <<'JS'
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const source = fs.readFileSync(process.argv[2], "utf8");

const calls = [], publications = [];
let toggle;
const status = { ZZ: { status: "idle", isLocked: false } };
const meters = [];
const statuses = { Idle: "idle", Dismissed: "dismissed", Initializing: "initializing", Listening: "listening", Processing: "processing", Error: "error" };
const context = {
  r: { app: { whenReady: () => Promise.resolve() } },
  e: { showInactive: () => {} },
  s: () => ({ error: () => {}, warn: () => {}, info: () => {} }),
  n: () => ({ error: () => {}, warn: () => {} }),
  A: status, q: status, L: status,
  I: { _W: statuses, KB: [] },
  a: { _W: statuses, SB: { Deeplink: "deeplink" } },
  W: { Qw: async () => calls.push("start"), US: async () => calls.push("stop") },
  ae: { RA: { prefs: null } },
  M: { H8: true }, ne: false, Q: { setEnabled: () => {} }, ie: { RA: { statusWindow: { isDestroyed: () => false, showInactive: () => {} } } }, noop: () => {},
  globalThis: {
    __wisprStatusSnapshot: state => ({ state: state.toLowerCase(), hands_free: status.ZZ.isLocked }),
    __wisprStatusBridge: { setToggleHandsFree: fn => { toggle = fn; }, publish: value => publications.push(value), publishMeter: value => meters.push(value) },
  },
  process: { platform: "darwin", resourcesPath: "/unused" },
};
vm.createContext(context);
vm.runInContext(source, context);
(async () => {
  assert.equal(typeof toggle, "function");
  for (const [state, locked, expected, mode] of [
    [statuses.Idle, false, "start", true],
    [statuses.Dismissed, false, "start", true],
    [statuses.Listening, true, "stop", false],
  ]) {
    calls.length = 0;
    status.ZZ.status = state;
    status.ZZ.isLocked = locked;
    assert.deepEqual({ ...await toggle() }, { hands_free: mode });
    assert.deepEqual(calls, [expected]);
  }
  for (const [state, locked] of [[statuses.Listening, false], [statuses.Processing, true], [statuses.Error, true]]) {
    calls.length = 0;
    status.ZZ.status = state;
    status.ZZ.isLocked = locked;
    assert.deepEqual({ ...await toggle() }, { ok: false, error: "not_toggleable" });
    assert.deepEqual(calls, []);
  }
  // The setter publishes only a real change of the lock.
  status.ZZ.isLocked = true;
  publications.length = 0;
  context.globalThis.setLocked(true);
  assert.deepEqual(publications, []);
  status.ZZ.isLocked = false;
  context.globalThis.setLocked(true);
  assert.deepEqual({ ...publications.pop() }, { state: "error", hands_free: true });
  // A transition away from capture withdraws the microphone meter; a
  // transition into capture does not.
  for (const [state, withdraws] of [[statuses.Initializing, false], [statuses.Listening, false], [statuses.Processing, true], [statuses.Idle, true]]) {
    meters.length = 0;
    publications.length = 0;
    context.publishStatus(state);
    assert.equal(meters.length, withdraws ? 1 : 0, state);
    assert.deepEqual({ ...publications.pop() }, { state, hands_free: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
JS
	run bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-status-bridge.sh" "$fixture"
	[[ $status -eq 0 ]]
	run node "$driver" "$fixture"
	[[ $status -eq 0 ]]
}

@test "status patch rejects a one-line bundle containing every marker" {
	local fake="$BATS_TEST_TMPDIR/all-markers.js"
	printf '%s\n' '/*WISPR_LINUX_STATUS_BRIDGE WISPR_LINUX_STATUS_BOOTSTRAP WISPR_LINUX_STATUS_LIFECYCLE WISPR_LINUX_STATUS_PUBLICATION WISPR_LINUX_STATUS_CONTROL WISPR_LINUX_STATUS_METER_MAIN WISPR_LINUX_STATUS_WINDOW_SUPPRESSED WISPR_LINUX_STATUS_DICTATION_RESHOW_SUPPRESSED*/' > "$fake"
	run bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-status-bridge.sh" "$fake"
	[[ $status -ne 0 ]]
}

@test "status patch leaves its current input intact when a later anchor fails" {
	[[ -n ${WISPR_FLOW_AUDIT_APP:-} && -f "$WISPR_FLOW_AUDIT_APP/.webpack/main/index.js" ]] || skip 'set WISPR_FLOW_AUDIT_APP to verified extracted 1.6.1337 app'
	local fake="$BATS_TEST_TMPDIR/rollback.js"
	cp "$WISPR_FLOW_AUDIT_APP/.webpack/main/index.js" "$fake"
	[[ ! -f "$WISPR_FLOW_AUDIT_APP/.webpack/main/index.js.orig" ]] || cp "$WISPR_FLOW_AUDIT_APP/.webpack/main/index.js.orig" "$fake"
	sed -i 's/M.H8&&!ne&&Q.setEnabled(!0),e.showInactive(),M.H8&&/missing-status-window-anchor/' "$fake"
	local before
	before=$(sha256sum "$fake")
	run bash "$BATS_TEST_DIRNAME/../scripts/patches/linux-status-bridge.sh" "$fake"
	[[ $status -ne 0 ]]
	[[ "$before" == "$(sha256sum "$fake")" ]]
}
