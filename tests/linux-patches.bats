#!/usr/bin/env bats
#
# linux-patches.bats
# Unit tests for the four renderer/main bundle patches added for the Linux port:
#   * linux-renderer-chrome.sh           -> remaps the <html> platform class linux->win32
#   * linux-window-frame.sh              -> frameless hub/settings window on Linux
#   * linux-renderer-treat-as-windows.sh -> widens each renderer's isWindows bind
#                                           (bridge stays honest; no preload touched)
#   * linux-deeplink.sh                  -> cold-start wispr-flow: argv parse on Linux
#   * linux-single-instance.sh           -> second launch exits at the lock check
#
# The real bundle is the proprietary, gitignored app -- not available in CI -- so
# each test drives a hermetic minified-JS FIXTURE carrying the exact anchor the
# patch keys on. Every patch is asserted to: apply (marker + transformation),
# leave unrelated sites alone, produce parseable JS (node --check, skipped if
# node is absent), be idempotent (second run is a no-op, byte-identical), and
# bail non-zero on a fixture whose anchor is absent (never silently no-op).
#

SCRIPT_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"
PATCH_DIR="$SCRIPT_DIR/../scripts/patches"

setup() {
	TEST_TMP=$(mktemp -d)
	export TEST_TMP
	FIX="$TEST_TMP/bundle.js"
	export FIX
}

teardown() {
	if [[ -n "${TEST_TMP:-}" && -d "$TEST_TMP" ]]; then
		rm -rf "$TEST_TMP"
	fi
}

# node --check the fixture, but only if node is installed (it is in the build
# env; a bare bats runner may lack it).
node_check() {
	if command -v node >/dev/null; then
		node --check "$1"
	fi
}

# Assert a second run is a no-op and the file is byte-identical to the first run.
assert_idempotent() {
	local script="$1" target="$2" before after
	before=$(md5sum "$target" | cut -d' ' -f1)
	run bash "$script" "$target"
	[[ "$status" -eq 0 ]]
	[[ "$output" == *lready\ patched* ]]
	after=$(md5sum "$target" | cut -d' ' -f1)
	[[ "$before" == "$after" ]]
}

write_hub_viewport_fixture() {
	cat > "$FIX" <<'JS'
const workArea = { x: 0, y: 0, width: 1280, height: 720 };
class BrowserWindow {
  constructor(config) {
    this.bounds = { x: 0, y: 0, width: config.width, height: config.height };
    this.webContents = {
      once: (_event, callback) => callback(),
      insertCSS: css => {
        this.css = css;
        return { catch: () => {} };
      },
    };
  }
  getBounds() { return this.bounds; }
  setBounds(bounds) { this.bounds = bounds; }
  setMinimumSize(width, height) { this.minimumSize = { width, height }; }
}

const i = {
  BrowserWindow,
  screen: { getDisplayMatching: () => ({ workArea }) },
};
const o = { Rj: () => ({ width: 1210, height: 750 }) };
const _ = { PF: {}, tD: false, eh: { width: 1140, height: 750 } };
const se=()=>{const e=(0,o.Rj)(_.PF),t={title:"Flow Hub",width:e.width,height:e.height,center:!0,resizable:!0};const n=new i.BrowserWindow(t);n.setMinimumSize(_.eh.width,_.eh.height);return n};
const hub = se();
const safe = hub.getBounds().height <= workArea.height
  && hub.minimumSize.height <= workArea.height
  && hub.css.includes('[data-testid="onboarding-cta"]')
  && hub.css.includes('position:sticky!important');
if (!safe) process.exit(1);
JS
}

# =============================================================================
# helper-env.sh
# =============================================================================

@test "helper-env: preserves the Wayland session for the real helper spawn" {
	# 1.6.1337 factors telemetry-only helper env construction into a factory.  Execute
	# the patched fixture rather than merely inspecting its source: the helper
	# spawn must inherit the session display variables it needs for native
	# Wayland injection.
	cat > "$FIX" <<'JS'
const process={env:{WAYLAND_DISPLAY:"wayland-1",XDG_RUNTIME_DIR:"/run/user/1000"}};
const a={app:{isPackaged:true}},f={kL:"dsn",M0:"production",yj:"segment",jd:"posthog",iP:false},N=(e=a.app.isPackaged)=>({sentryDSN:f.kL,environment:f.M0,segmentWriteKey:f.yj,postHogProjectKey:f.jd,sentryLocalDebug:f.iP?"true":"",developmentFileLogging:e?"false":"true"});
const observed=[];
const spawn=(command,options)=>{observed.push({command,options});return {pid:1}};
const E={RA:{helper:{}}};
const s="wispr-flow-linux-helper";
E.RA.helper.process=spawn(s,{stdio:["pipe","pipe","pipe","pipe"],env:N()});
if(observed.length!==1||observed[0].options.env.WAYLAND_DISPLAY!=="wayland-1"||observed[0].options.env.XDG_RUNTIME_DIR!=="/run/user/1000")process.exit(1);
JS
	run bash "$PATCH_DIR/helper-env.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	grep -q 'WISPR_LINUX_HELPER_ENV' "$FIX"
	node_check "$FIX"
	run node "$FIX"
	[[ "$status" -eq 0 ]]
}

# =============================================================================
# linux-renderer-chrome.sh
# =============================================================================

@test "chrome: remaps every classList.add(...platform.os) site, leaves others" {
	cat > "$FIX" <<'JS'
document.documentElement.classList.add(window.electron.platform.os);
function f(el){el.classList.add(window.electron.platform.os)}
requestAnimationFrame(()=>x.classList.add(Yw.animated));
JS
	run bash "$PATCH_DIR/linux-renderer-chrome.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	grep -q 'WISPR_LINUX_WIN32_CHROME' "$FIX"
	# both platform.os sites became a linux->win32 ternary
	[[ "$(grep -c '"linux"===window.electron.platform.os?"win32"' "$FIX")" -eq 2 ]]
	# the unrelated animated site is untouched
	grep -qF 'classList.add(Yw.animated)' "$FIX"
	node_check "$FIX"
}

@test "status-meter-renderer: enters the worklet handler before raw decoding" {
	cat > "$FIX" <<'JS'
class Vm {
	static async handleRecorderWorkletMessage(e){if(Array.from(e.data[0]).every(e=>0===e)){return}const t=e.data[0],a=Gm(t);}
}
JS
	bash "$PATCH_DIR/linux-status-meter-renderer.sh" "$FIX"
	grep -qF 'static async handleRecorderWorkletMessage(e){/*WISPR_LINUX_STATUS_METER_RENDERER_BEGIN*/' "$FIX"
	node_check "$FIX"
	assert_idempotent "$PATCH_DIR/linux-status-meter-renderer.sh" "$FIX"
}

@test "status-meter-renderer: rejects the old raw-decoder placement" {
	cat > "$FIX" <<'JS'
class Vm {
	static async handleRecorderWorkletMessage(e){if(Array.from(e.data[0]).every(e=>0===e)){return}/*WISPR_LINUX_STATUS_METER_RENDERER_BEGIN*/globalThis.__wisprStatusMeterRendererMessage??=(s=>(window.electron.ipc.send("wispr-flow-status-meter-v2",s),!0));if(globalThis.__wisprStatusMeterRendererMessage(e.data))return;/*WISPR_LINUX_STATUS_METER_RENDERER*/const t=e.data[0],a=Gm(t);}
}
JS
	run bash "$PATCH_DIR/linux-status-meter-renderer.sh" "$FIX"
	[[ $status -ne 0 ]]
}

@test "chrome: idempotent on second run" {
	cat > "$FIX" <<'JS'
document.documentElement.classList.add(window.electron.platform.os);
JS
	bash "$PATCH_DIR/linux-renderer-chrome.sh" "$FIX"
	assert_idempotent "$PATCH_DIR/linux-renderer-chrome.sh" "$FIX"
}

@test "chrome: bails non-zero when the anchor is absent" {
	cat > "$FIX" <<'JS'
requestAnimationFrame(()=>x.classList.add(Yw.animated));
JS
	run bash "$PATCH_DIR/linux-renderer-chrome.sh" "$FIX"
	[[ "$status" -ne 0 ]]
	! grep -q 'WISPR_LINUX_WIN32_CHROME' "$FIX"
}

# =============================================================================
# linux-window-frame.sh
# =============================================================================

@test "window-frame: widens the win32 hidden-titlebar predicate to include linux" {
	# The 1.5.695 mac branch dropped "hiddenInset" -- it now sets
	# {frame:!1,titleBarStyle:"hidden",trafficLightPosition,...}. The anchor no
	# longer keys on the mac branch, only on the win32 predicate + hidden assign.
	cat > "$FIX" <<'JS'
var s={tD:false},t={};
s.tD?Object.assign(t,{frame:!1,titleBarStyle:"hidden",trafficLightPosition:{x:1e4,y:10},transparent:!0,hasShadow:!0}):"win32"===process.platform&&Object.assign(t,{titleBarStyle:"hidden",autoHideMenuBar:!0});
JS
	run bash "$PATCH_DIR/linux-window-frame.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	grep -q 'WISPR_LINUX_FRAMELESS' "$FIX"
	grep -qF '"win32"===process.platform||"linux"===process.platform' "$FIX"
	# the mac branch is left untouched
	grep -qF 'trafficLightPosition:{x:1e4,y:10}' "$FIX"
	node_check "$FIX"
}

@test "window-frame: idempotent on second run" {
	cat > "$FIX" <<'JS'
var s={tD:false},t={};
s.tD?Object.assign(t,{frame:!1,titleBarStyle:"hidden",trafficLightPosition:{x:1e4,y:10},transparent:!0,hasShadow:!0}):"win32"===process.platform&&Object.assign(t,{titleBarStyle:"hidden",autoHideMenuBar:!0});
JS
	bash "$PATCH_DIR/linux-window-frame.sh" "$FIX"
	assert_idempotent "$PATCH_DIR/linux-window-frame.sh" "$FIX"
}

@test "window-frame: bails non-zero when no matching window config exists" {
	cat > "$FIX" <<'JS'
var t={};Object.assign(t,{titleBarStyle:"default"});
JS
	run bash "$PATCH_DIR/linux-window-frame.sh" "$FIX"
	[[ "$status" -ne 0 ]]
	! grep -q 'WISPR_LINUX_FRAMELESS' "$FIX"
}

# =============================================================================
# linux-hub-viewport.sh
# =============================================================================

@test "hub-viewport: bounds Flow Hub and keeps onboarding Continue available" {
	write_hub_viewport_fixture
	run bash "$PATCH_DIR/linux-hub-viewport.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	grep -q 'WISPR_LINUX_HUB_VIEWPORT' "$FIX"
	grep -qF 'Math.min(_.eh.height,e.height)' "$FIX"
	grep -qF 'position:sticky!important' "$FIX"
	node_check "$FIX"
	run node "$FIX"
	[[ "$status" -eq 0 ]]
}

@test "hub-viewport: idempotent on second run" {
	write_hub_viewport_fixture
	bash "$PATCH_DIR/linux-hub-viewport.sh" "$FIX"
	assert_idempotent "$PATCH_DIR/linux-hub-viewport.sh" "$FIX"
}

@test "hub-viewport: bails non-zero when Flow Hub sizing anchor is absent" {
	cat > "$FIX" <<'JS'
const t = { title: "Another Window", width: 1210, height: 750 };
const n = new BrowserWindow(t);
n.setMinimumSize(1140, 750);
JS
	run bash "$PATCH_DIR/linux-hub-viewport.sh" "$FIX"
	[[ "$status" -ne 0 ]]
	! grep -q 'WISPR_LINUX_HUB_VIEWPORT' "$FIX"
}

# =============================================================================
# linux-renderer-treat-as-windows.sh
# =============================================================================

@test "treat-as-windows: widens the isWindows bind to include linux, honest bridge" {
	cat > "$FIX" <<'JS'
const y="undefined"!=typeof window?window.electron:void 0,$=y?.platform?.isMacOS??!1,x=y?.platform?.isWindows??!1,k="2025-03-01";
const na=x?Yi:Li,delay=x?500:100;
JS
	run bash "$PATCH_DIR/linux-renderer-treat-as-windows.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	grep -q 'WISPR_LINUX_RENDERER_ISWIN' "$FIX"
	# the bind is widened, reusing the SAME window.electron local (y) for the OS check
	grep -qF 'x=((y?.platform?.isWindows??!1)||"linux"===y?.platform?.os)/*WISPR_LINUX_RENDERER_ISWIN*/' "$FIX"
	# isMacOS bind is untouched; the bridge property name itself is never flipped
	grep -qF '$=y?.platform?.isMacOS??!1' "$FIX"
	# downstream consumers (na, delay) are left exactly as-is -- they ride on x
	grep -qF 'na=x?Yi:Li' "$FIX"
	grep -qF 'delay=x?500:100' "$FIX"
	node_check "$FIX"
}

@test "treat-as-windows: idempotent on second run" {
	cat > "$FIX" <<'JS'
const y=window.electron,$=y?.platform?.isMacOS??!1,x=y?.platform?.isWindows??!1;
JS
	bash "$PATCH_DIR/linux-renderer-treat-as-windows.sh" "$FIX"
	assert_idempotent "$PATCH_DIR/linux-renderer-treat-as-windows.sh" "$FIX"
}

@test "treat-as-windows: bails non-zero when the renderer has no isWindows bind" {
	cat > "$FIX" <<'JS'
const y=window.electron,$=y?.platform?.isMacOS??!1;
JS
	run bash "$PATCH_DIR/linux-renderer-treat-as-windows.sh" "$FIX"
	[[ "$status" -ne 0 ]]
	! grep -q 'WISPR_LINUX_RENDERER_ISWIN' "$FIX"
}

# =============================================================================
# linux-deeplink.sh
# =============================================================================

@test "deeplink: widens the cold-start win32 argv guard to include linux" {
	cat > "$FIX" <<'JS'
function L(x){}function B(x){return x}
if(f.H8){const e=B(process.argv.find(e=>e.startsWith("wispr-flow:")||e.startsWith("wispr-flow/")));e&&L(e)}
JS
	run bash "$PATCH_DIR/linux-deeplink.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	grep -q 'WISPR_LINUX_DEEPLINK' "$FIX"
	grep -qF 'if(f.H8||"linux"===process.platform){' "$FIX"
	node_check "$FIX"
}

@test "deeplink: idempotent on second run" {
	cat > "$FIX" <<'JS'
function L(x){}function B(x){return x}
if(f.H8){const e=B(process.argv.find(e=>e.startsWith("wispr-flow:")||e.startsWith("wispr-flow/")));e&&L(e)}
JS
	bash "$PATCH_DIR/linux-deeplink.sh" "$FIX"
	assert_idempotent "$PATCH_DIR/linux-deeplink.sh" "$FIX"
}

@test "deeplink: leaves the cross-platform second-instance handler untouched" {
	# second-instance scans r.find(...), NOT process.argv.find(...) -- the anchor
	# must not match it, so the patch must bail (0 cold-start guards present).
	cat > "$FIX" <<'JS'
function L(x){}function B(x){return x}
app.on("second-instance",(e,r)=>{if(f.H8){const u=B(r.find(e=>e.startsWith("wispr-flow:")));u&&L(u)}});
JS
	run bash "$PATCH_DIR/linux-deeplink.sh" "$FIX"
	[[ "$status" -ne 0 ]]
	! grep -q 'WISPR_LINUX_DEEPLINK' "$FIX"
}

# =============================================================================
# linux-single-instance.sh
# =============================================================================

write_single_instance_fixture() {
	# The 1.6.1337 entry closure takes the lock and exits a losing launch
	# before the application module is required.  The fake process.exit and
	# app.exit throw, as the real ones end the process.
	cat > "$FIX" <<'JS'
const calls=[];const n=()=>({warn:m=>calls.push(m)});
const process={platform:"@PLATFORM@",exit:c=>{calls.push("process.exit:"+c);throw 0}};
const e={app:{requestSingleInstanceLock:()=>!1,exit:c=>{calls.push("exit:"+c);throw 0}}};
const s=m=>calls.push("require:"+m);
try{(()=>{e.app.requestSingleInstanceLock()||(n().warn("App is already running, exiting"),process.exit(0)),s(28341)})()}catch(_){}
console.log(calls.join(","));
JS
	sed -i "s/@PLATFORM@/${1:-linux}/" "$FIX"
}

@test "single-instance: losing launch exits at the lock check on linux" {
	write_single_instance_fixture
	run bash "$PATCH_DIR/linux-single-instance.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	grep -q 'WISPR_LINUX_SINGLE_INSTANCE_EXIT' "$FIX"
	grep -qF '"linux"===process.platform?e.app.exit(0):process.exit(0))' "$FIX"
	node_check "$FIX"
	if command -v node >/dev/null; then
		run node "$FIX"
		[[ "$output" == "App is already running, exiting,exit:0" ]]
	fi
}

@test "single-instance: other platforms keep the vendor process.exit" {
	write_single_instance_fixture darwin
	run bash "$PATCH_DIR/linux-single-instance.sh" "$FIX"
	[[ "$status" -eq 0 ]]
	if command -v node >/dev/null; then
		run node "$FIX"
		[[ "$output" == "App is already running, exiting,process.exit:0" ]]
	fi
}

@test "single-instance: idempotent on second run" {
	write_single_instance_fixture
	bash "$PATCH_DIR/linux-single-instance.sh" "$FIX"
	assert_idempotent "$PATCH_DIR/linux-single-instance.sh" "$FIX"
}

@test "single-instance: bails non-zero when the lock guard is absent" {
	cat > "$FIX" <<'JS'
const e={app:{quit(){}}};e.app.quit();
JS
	run bash "$PATCH_DIR/linux-single-instance.sh" "$FIX"
	[[ "$status" -ne 0 ]]
	! grep -q 'WISPR_LINUX_SINGLE_INSTANCE_EXIT' "$FIX"
}

@test "single-instance: bails non-zero on the 1.6.774 quit-after-return guard" {
	cat > "$FIX" <<'JS'
const n=()=>({warn(){}});const e={app:{requestSingleInstanceLock:()=>!1,quit(){}}};
(()=>{if(!e.app.requestSingleInstanceLock())return n().warn("App is already running, quitting"),void e.app.quit()})();
JS
	run bash "$PATCH_DIR/linux-single-instance.sh" "$FIX"
	[[ "$status" -ne 0 ]]
	! grep -q 'WISPR_LINUX_SINGLE_INSTANCE_EXIT' "$FIX"
}
