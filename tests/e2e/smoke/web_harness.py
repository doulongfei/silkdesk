"""Chrome launcher, diagnostics collector, and mock HTTP handler for web_smoke.py."""

from __future__ import annotations

import http.server
import json
import os
import platform
import shutil
import subprocess
import threading
import time
import urllib.parse
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

EXTENSION_PREFIXES = ("chrome-extension://", "moz-extension://")

MOCK_STATUS: dict[str, Any] = {
    "name": "smoke-host",
    "platform": "darwin",
    "screenRecording": True,
    "accessibility": True,
    "virtualDisplays": True,
    "sameDevice": False,
    "displays": [],
    "language": "en",
    "update": None,
}


def find_chrome(explicit: str | None = None) -> str:
    candidates: list[str] = []
    if explicit:
        candidates.append(explicit)
    env_chrome = os.environ.get("CHROME")
    if env_chrome:
        candidates.append(env_chrome)

    system = platform.system()
    if system == "Darwin":
        candidates.extend([
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary",
            "/Applications/Chromium.app/Contents/MacOS/Chromium",
            "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
        ])
    elif system == "Windows":
        for root in (
            os.environ.get("PROGRAMFILES", r"C:\Program Files"),
            os.environ.get("PROGRAMFILES(X86)", r"C:\Program Files (x86)"),
            os.environ.get("LOCALAPPDATA", ""),
        ):
            if not root:
                continue
            candidates.append(os.path.join(root, "Google", "Chrome", "Application", "chrome.exe"))
            candidates.append(os.path.join(root, "Microsoft", "Edge", "Application", "msedge.exe"))
    else:
        for name in ("google-chrome", "google-chrome-stable", "chromium", "chromium-browser"):
            found = shutil.which(name)
            if found:
                candidates.append(found)

    for path in candidates:
        if path and os.path.isfile(path):
            return path
    raise FileNotFoundError(
        "Could not locate Chrome/Chromium executable. Set CHROME env var or pass --chrome."
    )


def _tail_stderr(stderr_file: Path, max_lines: int = 20) -> str:
    try:
        lines = stderr_file.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return ""
    tail = "\n".join(lines[-max_lines:]).strip()
    return f"\nChrome stderr:\n{tail}" if tail else ""


def launch_chrome(
    chrome_path: str,
    profile_dir: Path,
    *,
    headed: bool = False,
    extra_flags: list[str] | None = None,
    startup_timeout: float = 30.0,
) -> tuple[subprocess.Popen[bytes], str]:
    flags = [
        chrome_path,
        *([] if headed else ["--headless=new"]),
        "--disable-extensions",
        "--no-first-run",
        "--no-default-browser-check",
        f"--user-data-dir={profile_dir}",
        "--remote-debugging-port=0",
        "--lang=en-US",
        "--window-size=1280,900",
    ]
    if extra_flags:
        flags.extend(extra_flags)
    if not headed and platform.system() == "Linux":
        flags.extend(["--no-sandbox", "--disable-dev-shm-usage", "--disable-gpu"])
    flags.append("about:blank")

    stderr_file = profile_dir / "chrome-stderr.log"
    with stderr_file.open("wb") as stderr_handle:
        proc = subprocess.Popen(
            flags,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=stderr_handle,
        )
    port_file = profile_dir / "DevToolsActivePort"
    deadline = time.monotonic() + startup_timeout
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise RuntimeError(
                f"Chrome exited unexpectedly with code {proc.returncode}{_tail_stderr(stderr_file)}"
            )
        if port_file.is_file():
            try:
                lines = port_file.read_text(encoding="utf-8").strip().splitlines()
                if len(lines) >= 2 and lines[0].isdigit():
                    return proc, f"ws://127.0.0.1:{lines[0]}{lines[1]}"
            except OSError:
                pass
        time.sleep(0.05)

    if proc.poll() is None:
        try:
            proc.terminate()
            proc.wait(timeout=5.0)
        except Exception:
            try:
                proc.kill()
                proc.wait(timeout=3.0)
            except Exception:
                pass
    raise TimeoutError(f"Timed out waiting for Chrome DevToolsActivePort{_tail_stderr(stderr_file)}")


def open_cdp_target(cdp: Any) -> tuple[str, str]:
    target_id = cdp.call("Target.createTarget", {"url": "about:blank"})["targetId"]
    sid = cdp.call("Target.attachToTarget", {"targetId": target_id, "flatten": True})["sessionId"]
    cdp.call("Target.activateTarget", {"targetId": target_id})
    cdp.call("Page.enable", session_id=sid)
    cdp.call("Runtime.enable", session_id=sid)
    cdp.call("Network.enable", session_id=sid)
    return target_id, sid


def close_cdp_target(cdp: Any, target_id: str, sid: str, *, clear_touch: bool = False) -> None:
    try:
        cdp.call("Emulation.clearDeviceMetricsOverride", session_id=sid)
    except Exception:
        pass
    if clear_touch:
        try:
            cdp.call("Emulation.setTouchEmulationEnabled", {"enabled": False}, session_id=sid)
        except Exception:
            pass
    try:
        cdp.call("Target.closeTarget", {"targetId": target_id})
    except Exception:
        pass


def _is_extension_url(url: str | None) -> bool:
    return bool(url) and any(url.startswith(p) for p in EXTENSION_PREFIXES)


def _stack_has_extension(stack: dict[str, Any] | None) -> bool:
    while stack:
        for frame in stack.get("callFrames") or []:
            if _is_extension_url(frame.get("url")):
                return True
        stack = stack.get("parent")
    return False


@dataclass
class Diagnostics:
    console_errors: list[str] = field(default_factory=list)
    page_errors: list[str] = field(default_factory=list)
    http_errors: list[str] = field(default_factory=list)
    lock: threading.Lock = field(default_factory=threading.Lock)

    def handle_event(self, method: str, params: dict[str, Any]) -> None:
        if method == "Runtime.exceptionThrown":
            details = params.get("exceptionDetails") or {}
            if _is_extension_url(details.get("url")) or _stack_has_extension(details.get("stackTrace")):
                return
            text = (details.get("exception") or {}).get("description") or details.get("text") or "Uncaught exception"
            with self.lock:
                self.page_errors.append(str(text).splitlines()[0][:240])
        elif method == "Runtime.consoleAPICalled":
            if params.get("type") != "error":
                return
            if _stack_has_extension(params.get("stackTrace")):
                return
            parts = []
            for arg in params.get("args") or []:
                if "value" in arg:
                    parts.append(str(arg["value"]))
                elif "description" in arg:
                    parts.append(str(arg["description"]))
            msg = " ".join(parts) or "console.error"
            with self.lock:
                self.console_errors.append(msg.splitlines()[0][:240])
        elif method == "Network.responseReceived":
            resp = params.get("response") or {}
            url = str(resp.get("url") or "")
            if _is_extension_url(url):
                return
            status = int(resp.get("status") or 0)
            if status >= 400:
                with self.lock:
                    self.http_errors.append(f"HTTP {status} {url}")


class SmokeHTTPHandler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        ".js": "text/javascript; charset=utf-8",
        ".mjs": "text/javascript; charset=utf-8",
        ".css": "text/css; charset=utf-8",
        ".html": "text/html; charset=utf-8",
        ".svg": "image/svg+xml",
        ".png": "image/png",
        ".json": "application/json",
        ".webmanifest": "application/manifest+json",
    }

    status_state: dict[str, Any] = MOCK_STATUS
    mode_requests: list[tuple[str, dict[str, Any]]] = []
    offer_requests: list[dict[str, Any]] = []
    win_modes: list[dict[str, int]] = []
    race_hooks: dict[str, Any] = {}

    def log_message(self, format: str, *args: Any) -> None:
        pass

    def _send_json(self, payload: dict[str, Any] | list[Any], status: int = 200) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if path == "/api/status":
            body = json.dumps(self.status_state).encode("utf-8")
            gate = self.race_hooks.get("stale_status_gate")
            if gate is not None and not gate.is_set():
                with self.race_hooks["lock"]:
                    self.race_hooks["stale_held"] += 1
                gate.wait(timeout=5.0)
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                with self.race_hooks["lock"]:
                    self.race_hooks["stale_sent"] += 1
                return
            self._send_json(self.status_state)
            return
        if path == "/api/config":
            self._send_json({})
            return
        if path.startswith("/api/displays/") and path.endswith("/modes"):
            self._send_json(self.win_modes)
            return
        if path.startswith("/api/sessions/") and path.endswith("/stats"):
            self._send_json({})
            return
        if path == "/presentation-watchdog.js":
            src = Path(__file__).resolve().parents[3] / "web" / "presentation-watchdog.js"
            body = src.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/javascript; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == "/favicon.ico":
            self.send_response(204)
            self.end_headers()
            return
        if path.startswith("/display/"):
            self.path = "/index.html"
        super().do_GET()

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length > 0 else b""
        body: dict[str, Any] = {}
        if raw:
            try:
                body = json.loads(raw.decode("utf-8"))
            except ValueError:
                body = {}
        path = urllib.parse.urlsplit(self.path).path
        if path == "/api/offer":
            self.offer_requests.append(body)
            self._send_json({"sessionID": "smoke-1", "sdp": ""})
            return
        if path.startswith("/api/displays/") and path.endswith("/mode"):
            post_gate = self.race_hooks.get("mode_post_gate")
            if post_gate is not None and not post_gate.is_set():
                self.race_hooks["mode_post_seen"].set()
                post_gate.wait(timeout=5.0)
            self.mode_requests.append((path, body))
            disp_id = urllib.parse.unquote(path[len("/api/displays/"):-len("/mode")])
            for disp in self.status_state.get("displays") or []:
                if disp.get("id") == disp_id:
                    w = int(body.get("width") or disp["width"])
                    h = int(body.get("height") or disp["height"])
                    if self.status_state.get("platform") == "windows":
                        disp["width"] = w
                        disp["height"] = h
                        disp["pixelWidth"] = w
                        disp["pixelHeight"] = h
                    else:
                        scale = 2 if body.get("hiDPI") else 1
                        disp["width"] = w
                        disp["height"] = h
                        disp["pixelWidth"] = w * scale
                        disp["pixelHeight"] = h * scale
                    payload = dict(disp)
                    if self.race_hooks.get("mode_reconnect_required"):
                        payload["reconnectRequired"] = True
                    self._send_json(payload)
                    return
        self._send_json({"ok": True})

    def do_DELETE(self) -> None:
        self._send_json({"ok": True})


def run_swap_ctrl_cmd_check(
    cdp: Any,
    session_id: str,
    status_state: dict[str, Any],
    wait_until: Any,
) -> None:
    """Verify cross-OS Swap Ctrl / Cmd UI toggle swaps ControlLeft <-> MetaLeft in binary DataChannel frames."""
    is_mac = bool(cdp.evaluate("/Mac/i.test(navigator.platform || navigator.userAgent || '')", session_id))
    status_state["platform"] = "windows" if is_mac else "macos"
    status_state["displays"] = [
        {
            "id": "swap-1",
            "name": "Swap Display",
            "width": 1920,
            "height": 1080,
            "pixelWidth": 1920,
            "pixelHeight": 1080,
            "primary": True,
            "isVirtual": False,
        }
    ]
    if not is_mac:
        status_state["displays"].append(dict(status_state["displays"][0], id="swap-2", primary=False))
    cdp.evaluate(
        """(() => {
          localStorage.removeItem('silkdesk.swapCtrlCmd');
          window.__swapOrigCreateDC = RTCPeerConnection.prototype.createDataChannel;
          window.__swapOrigRemote = RTCPeerConnection.prototype.setRemoteDescription;
          RTCPeerConnection.prototype.setRemoteDescription = async function(desc) {
            await window.__swapOrigRemote.call(this, desc);
            // The LAN telemetry sample uses a synthetic track with no ICE peer.
            if (window.__lanStats) Object.defineProperty(this, 'connectionState', {
              configurable:true, get:()=>this.signalingState === 'closed' ? 'closed' : 'connected',
            });
            // A mocked open data channel alone must not release the input gate.
            const initial = window.__swapKeyFrames.length;
            const changed = window.__swapPath !== location.pathname;
            window.__swapPath = location.pathname;
            const stage = document.getElementById('stage');
            stage.focus();
            if (changed) for (const type of ['keydown','keyup']) {
              stage.dispatchEvent(new KeyboardEvent(type,{code:'KeyV',key:'v',bubbles:true,cancelable:true}));
            }
            if (changed && window.__swapKeyFrames.length !== initial) window.__swapLeak = true;
            const canvas = document.createElement('canvas');
            const track = canvas.captureStream(10).getVideoTracks()[0];
            this.ontrack({track,receiver:{}});
            canvas.getContext('2d').fillRect(0,0,10,10);
            track.requestFrame();
          };
          window.__swapKeyFrames = [];
          window.__swapInputOpen = false;
          const dec = new TextDecoder();
          RTCPeerConnection.prototype.createDataChannel = function (label, opts) {
            if (label === 'input') {
              window.__swapInputOpen = false;
              return {
                label,
                readyState: 'open',
                bufferedAmount: 0,
                bufferedAmountLowThreshold: 0,
                addEventListener() {},
                removeEventListener() {},
                close() {},
                send(data) {
                  if (data === 'video-ready') window.__swapInputOpen = true;
                  const u8 = data instanceof Uint8Array
                    ? data
                    : ArrayBuffer.isView(data)
                      ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength)
                      : data instanceof ArrayBuffer
                        ? new Uint8Array(data)
                        : null;
                  if (u8 && u8.length >= 4 && (u8[0] === 5 || u8[0] === 6)) {
                    const n = u8[3];
                    window.__swapKeyFrames.push({
                      op: u8[0],
                      mods: u8[1],
                      repeat: u8[2],
                      code: dec.decode(u8.subarray(4, 4 + n)),
                    });
                  }
                },
              };
            }
            return window.__swapOrigCreateDC.call(this, label, opts);
          };
          document.getElementById('reconnect').click();
        })()""",
        session_id,
    )
    try:
        wait_until(
            lambda: cdp.evaluate("location.pathname === '/display/swap-1' && window.__swapInputOpen === true", session_id),
            "Timed out receiving swap-1 first frame and input DataChannel",
        )
        if cdp.evaluate("!!window.__swapLeak", session_id):
            raise RuntimeError("Key was sent before the replacement display produced video")
        res = cdp.evaluate(
            """(() => {
              const stage = document.getElementById('stage');
              const firePair = () => {
                window.__swapKeyFrames.length = 0;
                stage.focus();
                stage.dispatchEvent(new KeyboardEvent('keydown', { code: 'ControlLeft', key: 'Control', ctrlKey: true, cancelable: true, bubbles: true }));
                stage.dispatchEvent(new KeyboardEvent('keyup', { code: 'ControlLeft', key: 'Control', ctrlKey: false, cancelable: true, bubbles: true }));
                stage.dispatchEvent(new KeyboardEvent('keydown', { code: 'MetaLeft', key: 'Meta', metaKey: true, cancelable: true, bubbles: true }));
                stage.dispatchEvent(new KeyboardEvent('keyup', { code: 'MetaLeft', key: 'Meta', metaKey: false, cancelable: true, bubbles: true }));
                return window.__swapKeyFrames.slice();
              };
              const findSwapButtons = () => {
                document.getElementById('qualityButton').click();
                if (document.querySelector('#panel [data-open-keyboard], #panel [data-physical-key], #panel .readings, #panel [data-hud]'))
                  throw Error('Unexpected keyboard or telemetry in picture settings');
                document.getElementById('keyboardButton').click();
                if (document.querySelector('#panel [data-page=mapping]')) {
                  document.querySelector('#panel [data-page=mapping]').click();
                  return {off: document.getElementById('nativeKeys'), on: document.getElementById('symmetricKeys')};
                }
                const details = document.querySelector('#panel details');
                if (details) details.open = true;
                for (const field of document.querySelectorAll('#panel .field')) {
                  if (field.textContent.includes('Swap Ctrl / Cmd')) {
                    const btns = [...field.querySelectorAll('button')];
                    return { off: btns[0] || null, on: btns[1] || null };
                  }
                }
                return { off: null, on: null };
              };
              const before = firePair();
              const { off, on } = findSwapButtons();
              if (!off || !on) return { error: 'Swap Ctrl / Cmd segmented control not found' };
              const initialOff = off.getAttribute('aria-pressed');
              on.click();
              const onPressed = on.getAttribute('aria-pressed');
              const storedOn = localStorage.getItem('silkdesk.swapCtrlCmd');
              document.getElementById('panel').close();
              const swapped = firePair();
              const again = findSwapButtons();
              again.off.click();
              const offPressed = again.off.getAttribute('aria-pressed');
              const storedOff = localStorage.getItem('silkdesk.swapCtrlCmd');
              document.getElementById('panel').close();
              return { before, swapped, initialOff, onPressed, storedOn, offPressed, storedOff };
            })()""",
            session_id,
        )
        expected_before = [
            {"op": 5, "mods": 2, "repeat": 0, "code": "ControlLeft"},
            {"op": 6, "mods": 0, "repeat": 0, "code": "ControlLeft"},
            {"op": 5, "mods": 8, "repeat": 0, "code": "MetaLeft"},
            {"op": 6, "mods": 0, "repeat": 0, "code": "MetaLeft"},
        ]
        expected_swapped = [
            {"op": 5, "mods": 8, "repeat": 0, "code": "MetaLeft"},
            {"op": 6, "mods": 0, "repeat": 0, "code": "MetaLeft"},
            {"op": 5, "mods": 2, "repeat": 0, "code": "ControlLeft"},
            {"op": 6, "mods": 0, "repeat": 0, "code": "ControlLeft"},
        ]
        if (
            res.get("error")
            or res.get("before") != expected_before
            or res.get("swapped") != expected_swapped
            or res.get("initialOff") != "true"
            or res.get("onPressed") != "true"
            or res.get("storedOn") != "1"
            or res.get("offPressed") != "true"
            or res.get("storedOff") != "0"
        ):
            raise RuntimeError(f"Cross-OS Swap Ctrl / Cmd E2E check failed: {res!r}")
        if not is_mac:
            keys = cdp.evaluate(
                """(() => {
                  const stage = document.getElementById('stage');
                  const frames = window.__swapKeyFrames;
                  frames.length = 0;
                  const take = () => frames.splice(0).map(f => [f.op, f.code, f.mods]);
                  const fire = (type, code, init) => stage.dispatchEvent(new KeyboardEvent(
                    type, { code, key: code, bubbles: true, cancelable: true, ...init }));
                  stage.focus();
                  const esc = fire('keydown', 'Escape');
                  fire('keyup', 'Escape');
                  const direct = take();
                  const f11 = fire('keydown', 'F11');
                  fire('keyup', 'F11');
                  fire('keydown', 'Escape', { isComposing: true });
                  fire('keyup', 'Escape');
                  const local = take();
                  const chord = { ctrlKey: true, altKey: true };
                  fire('keydown', 'ControlLeft', { ctrlKey: true });
                  fire('keydown', 'AltLeft', chord);
                  stage.dispatchEvent(new MouseEvent('mousemove', {...chord,bubbles:true,clientX:400,clientY:300}));
                  fire('keydown', 'KeyE', chord);
                  fire('keydown', 'KeyE', { ...chord, repeat: true });
                  fire('keyup', 'AltLeft', { ctrlKey: true });
                  fire('keyup', 'ControlLeft');
                  fire('keyup', 'KeyE');
                  const fallback = take();
                  document.getElementById('remoteEsc').click();
                  const button = take();
                  document.getElementById('keyboardButton').click();
                  fire('keydown', 'Escape');
                  fire('keyup', 'Escape');
                  const menu = take();
                  document.querySelector('[data-send-remote="Tab"]').click();
                  return [esc, direct, f11, local, fallback, button, menu, take()];
                })()""",
                session_id,
            )
            escape = [[5, "Escape", 0], [6, "Escape", 0]]
            if keys != [
                False, escape, True, [],
                escape,
                escape, [], [[5, "MetaLeft", 8], [5, "Tab", 8], [6, "Tab", 8], [6, "MetaLeft", 0]],
            ]:
                raise RuntimeError(f"Fullscreen key routing failed: {keys!r}")
            routed = cdp.evaluate(
                """(() => {
                  const stage = document.getElementById('stage');
                  const frames = window.__swapKeyFrames;
                  const fire = (type, code, init) => stage.dispatchEvent(new KeyboardEvent(
                    type, {code, key: code, bubbles: true, cancelable: true, ...init}));
                  document.getElementById('keyboardButton').click();
                  document.getElementById('symmetricKeys').click();
                  const probe = document.getElementById('keyProbe');
                  document.querySelector('#panel [data-page=diagnostics]').click();
                  probe.closest('details').open = true;
                  probe.click();
                  probe.dispatchEvent(new KeyboardEvent('keydown', {code:'MetaRight', bubbles:true}));
                  const label = probe.textContent;
                  probe.dispatchEvent(new KeyboardEvent('keyup', {code:'MetaRight'}));
                  for (const code of ['AltLeft','Tab']) probe.dispatchEvent(new KeyboardEvent('keydown', {code,altKey:true}));
                  if (!probe.textContent.includes('CommandLeft + Tab') || frames.length) throw Error('Probe: ' + probe.textContent);
                  document.getElementById('panel').close();
                  stage.focus();
                  frames.length = 0;
                  for (const side of ['Left','Right']) {
                    for (const [name,flag] of [['Control','ctrlKey'],['Meta','metaKey'],['Alt','altKey']]) {
                      fire('keydown', name + side, {[flag]:true});
                      fire('keyup', name + side);
                    }
                  }
                  fire('keydown', 'AltLeft', {altKey:true});
                  for (let n = 0; n < 2; ++n) {
                    fire('keydown', 'Tab', {altKey:true});
                    fire('keyup', 'Tab', {altKey:true});
                  }
                  fire('keyup', 'AltLeft');
                  fire('keydown', 'ControlRight', {ctrlKey:true});
                  fire('keydown', 'KeyS', {ctrlKey:true});
                  window.dispatchEvent(new Event('blur'));
                  fire('keyup', 'KeyS');
                  fire('keyup', 'ControlRight');
                  document.getElementById('keyboardButton').click();
                  document.getElementById('nativeKeys').click();
                  document.getElementById('panel').close();
                  return [label, frames.splice(0).map(f => [f.op, f.code, f.mods])];
                })()""",
                session_id,
            )
            expected = []
            for side in ("Left", "Right"):
                for name, mask in (("Meta", 8), ("Control", 2), ("Alt", 4)):
                    expected.extend([[5, name + side, mask], [6, name + side, 0]])
            expected += [[5, "MetaLeft", 8]] + [[5, "Tab", 8], [6, "Tab", 8]] * 2 + [[6, "MetaLeft", 0]]
            expected += [[5, "MetaRight", 8], [5, "KeyS", 8], [6, "MetaRight", 0], [6, "KeyS", 0]]
            if routed != ["MetaRight → ControlRight", expected]:
                raise RuntimeError(f"Symmetric shortcut routing mismatch: {routed!r}")
            controls = cdp.evaluate(
                """(() => {
                  const frames = window.__swapKeyFrames;
                  frames.length = 0;
                  const stage = document.getElementById('stage');
                  const key = (el, type, code, mods = {}) => el.dispatchEvent(new KeyboardEvent(
                    type, {code, key:code, bubbles:true, cancelable:true, ...mods}));
                  const panel = () => document.getElementById('keyboardButton').click();
                  const find = name => document.querySelector('[data-enable-action=' + name + ']');
                  panel();
                  document.querySelector('#panel [data-page=shortcuts]').click();
                  find('previousApp').closest('details').open = true;
                  if (find('previousApp').checked || find('release').checked) throw Error('Nonminimal defaults');
                  find('previousApp').click();
                  find('release').click();
                  const record = code => {
                    const b = document.querySelector('[data-record=keyboardPanel]');
                    b.click();
                    key(b, 'keydown', code, {ctrlKey:true,altKey:true});
                  };
                  record('KeyF');
                  const conflict = document.querySelector('.keyMessage').textContent;
                  if (!conflict.includes('Fullscreen')) throw Error('Missing collision warning ' + conflict);
                  record('KeyB');
                  document.getElementById('panel').close();
                  stage.focus();
                  key(stage, 'keydown', 'KeyB', {ctrlKey:true,altKey:true});
                  key(stage, 'keyup', 'KeyB');
                  if (!document.getElementById('panel').open) throw Error('Custom binding did not open panel');
                  document.getElementById('onceControl').click();
                  key(stage, 'keydown', 'KeyC');
                  key(stage, 'keyup', 'KeyC');
                  key(stage, 'keydown', 'KeyS');
                  key(stage, 'keyup', 'KeyS');
                  key(stage, 'keydown', 'AltLeft', {altKey:true});
                  key(stage, 'keydown', 'Tab', {altKey:true});
                  key(stage, 'keyup', 'Tab', {altKey:true});
                  key(stage, 'keydown', 'KeyQ', {altKey:true});
                  key(stage, 'keyup', 'KeyQ', {altKey:true});
                  key(stage, 'keyup', 'AltLeft');
                  return frames.splice(0).map(f => [f.op, f.code, f.mods]);
                })()""", session_id,
            )
            if controls != [
                [5, "ControlLeft", 2], [5, "KeyC", 2], [6, "KeyC", 2], [6, "ControlLeft", 0],
                [5, "KeyS", 0], [6, "KeyS", 0],
                [5, "MetaLeft", 8], [5, "Tab", 8], [6, "Tab", 8], [6, "MetaLeft", 0],
                [5, "AltLeft", 4], [5, "KeyQ", 4], [6, "KeyQ", 4], [6, "AltLeft", 0],
            ]:
                raise RuntimeError(f"Keyboard presets and recording failed: {controls!r}")
            # Use a genuine Chromium Fullscreen API session on loopback. DevTools
            # input verifies browser routing, not physical Windows shell shortcuts.
            cdp.call("Page.bringToFront", session_id=session_id)
            cdp.evaluate(
                """(() => {
                  delete document.fullscreenElement;
                  const stage = document.getElementById('stage');
                  stage.focus();
                  window.__swapKeyFrames.length = 0;
                  for (const type of ['keydown','keyup']) stage.dispatchEvent(new KeyboardEvent(
                    type, {code:'KeyF', key:'f', ctrlKey:true, altKey:true, bubbles:true, cancelable:true}));
                })()""", session_id, user_gesture=True,
            )
            wait_until(
                lambda: cdp.evaluate("""document.fullscreenElement === document.getElementById('viewer') &&
                    ['locked','requested','rejected','unavailable'].includes(document.getElementById('keyboardButton').dataset.lock)""", session_id),
                "Chrome fullscreen or keyboard capture did not settle",
            )
            state = cdp.evaluate("document.getElementById('keyboardButton').dataset.lock", session_id)
            print(f"Chromium fullscreen keyboard capture on loopback = {state}")
            if state == "locked":
                for kind in ("rawKeyDown", "keyUp"):
                    cdp.call("Input.dispatchKeyEvent", {
                        "type": kind, "key": "Escape", "code": "Escape", "windowsVirtualKeyCode": 27,
                    }, session_id=session_id)
            else:
                cdp.evaluate("document.getElementById('remoteEsc').click()", session_id)
            real = cdp.evaluate(
                """(() => {
                  const fs = document.fullscreenElement?.id;
                  const stage = document.getElementById('stage');
                  for (const code of ['KeyA','KeyZ']) for (const type of ['keydown','keyup']) {
                    stage.dispatchEvent(new KeyboardEvent(type,
                      {code, ctrlKey:true, altKey:true, bubbles:true, cancelable:true}));
                  }
                  return [fs, window.__swapKeyFrames.splice(0).map(f => [f.op,f.code,f.mods])];
                })()""", session_id,
            )
            if real != ["viewer", escape + [[5,"MetaLeft",8], [5,"Tab",8], [6,"Tab",8], [6,"MetaLeft",0]]]:
                raise RuntimeError(f"Chrome fullscreen remote input failed ({state}): {real!r}")
            wait_until(
                lambda: cdp.evaluate("!document.fullscreenElement && document.getElementById('keyboardButton').dataset.lock === 'off'", session_id),
                "Keyboard release did not exit fullscreen",
            )
            # Exercise the actual viewer and capture its outgoing data-channel frames.
            result = cdp.evaluate(
                """(() => {
                  const stage = document.getElementById('stage');
                  document.getElementById('keyboardButton').click();
                  document.getElementById('customKeys').click();
                  const menu = document.querySelector('[data-physical-key=AltLeft]');
                  if (!menu) return 'No modifier selector';
                  menu.value = 'Meta';
                  menu.dispatchEvent(new Event('change'));
                  document.getElementById('panel').close();
                  stage.focus();
                  const frames = window.__swapKeyFrames;
                  frames.length = 0;
                  const fire = (type, code, init) => stage.dispatchEvent(new KeyboardEvent(
                    type, { code, bubbles: true, cancelable: true, ...init }));
                  fire('keydown', 'AltLeft', { altKey: true });
                  fire('keydown', 'KeyS', { altKey: true });
                  fire('keyup', 'KeyS', { altKey: true });
                  fire('keyup', 'AltLeft', {});
                  const mapped = frames.map(f => [f.op, f.code, f.mods]);
                  frames.length = 0;
                  const chord = { altKey: true, ctrlKey: true };
                  fire('keydown', 'ControlLeft', { ctrlKey: true });
                  fire('keydown', 'AltLeft', chord);
                  fire('keydown', 'Digit2', chord);
                  fire('keydown', 'Digit2', { ...chord, repeat: true });
                  fire('keyup', 'AltLeft', { ctrlKey: true });
                  fire('keyup', 'ControlLeft', {});
                  fire('keyup', 'Digit2', {});
                  return [mapped, frames.map(f => f.code), frames.at(-1)?.mods ?? 0];
                })()""",
                session_id,
            )
            if result != [
                [[5, "MetaLeft", 8], [5, "KeyS", 8], [6, "KeyS", 8], [6, "MetaLeft", 0]],
                [], 0,
            ]:
                raise RuntimeError(f"Desktop shortcut event mismatch: {result!r}")
            wait_until(
                lambda: cdp.evaluate("location.pathname === '/display/swap-2'", session_id),
                "Ctrl+Alt+2 did not switch to the second physical display",
            )
            # Use the actual minified UI and a simulated Mac session. Capture the
            # wire parameters, including the live (no reconnect) bitrate update.
            cdp.evaluate(
                """(() => {
                  window.__lanFetch = window.fetch;
                  window.__lanStats = RTCPeerConnection.prototype.getStats;
                  window.__lanRequests = [];
                  let frame = 0;
                  RTCPeerConnection.prototype.getStats = async () => {
                    frame += 60;
                    return new Map([
                      ['v', { id:'v', type:'inbound-rtp', kind:'video', codecId:'c',
                         framesDecoded:frame, framesReceived:frame, framesDropped:0,
                         frameWidth:1920, frameHeight:1080, bytesReceived:frame*5000,
                         timestamp:frame*1000/60, packetsLost:0, packetsReceived:frame*3 }],
                      ['c', { mimeType:'video/H264' }]
                    ]);
                  };
                  window.fetch = (url, opts) => {
                    if (String(url).endsWith('/stats')) return Promise.resolve(new Response(JSON.stringify({
                      framesEncoded:frame, framesCaptured:frame, framesSent:frame,
                      sampleTimeMs: frame*1000/60, bitrateCap:60000000, targetBitrate:18000000,
                      encoderImplementation:'VideoToolbox', requestedFps:60
                    })));
                    if (opts?.body && (url.endsWith('/offer') || url.endsWith('/stream')))
                      window.__lanRequests.push([url, JSON.parse(opts.body)]);
                    return window.__lanFetch(url, opts);
                  };
                  document.getElementById('qualityButton').click();
                  document.querySelector('[data-mode="lan"]').click();
                  const size = document.querySelector('[data-profile="lanSize"]');
                  size.value = '1080';
                  size.dispatchEvent(new Event('change'));
                })()""", session_id)
            wait_until(
                lambda: cdp.evaluate("""window.__lanRequests.some(([url,p]) =>
                  url.endsWith('/offer') && p.lanPerformance && p.displayID === 'swap-2' &&
                  p.fps === 60 && p.maxWidth === 1920 && p.maxHeight === 1080 &&
                  p.maxBitrateMbps === 35)""", session_id),
                "Missing LAN offer after switching displays")
            cdp.evaluate("""(() => {
              const cap = document.querySelector('[data-profile="lanCap"]');
              cap.value = '60';
              cap.dispatchEvent(new Event('change'));
              if (document.querySelector('#panel [data-hud],#panel .readings,#panel .pageGroup,#panel .panelActionBtn'))
                throw Error('Quality panel contains diagnostic or keyboard controls');
              document.getElementById('networkButton').click();
              if (document.querySelector('#panel [data-mode],#panel select,#panel [data-open-keyboard]') ||
                  document.querySelector('#panel details').open) throw Error('Network panel not isolated');
              document.querySelector('[data-hud] button:last-child').click();
              document.querySelector('#panel details').open = true;
            })()""", session_id)
            wait_until(
                lambda: cdp.evaluate("""window.__lanRequests.some(([url,p]) =>
                  url.endsWith('/stream') && p.maxBitrateMbps === 60 && p.updateBitrate) &&
                  document.getElementById('statsHudText').textContent.includes('60/60 fps') &&
                  document.querySelector('.readings').textContent.includes('18.0 / 60.0')""", session_id),
                "Live bitrate update or synchronized LAN telemetry failed")
            persisted = cdp.evaluate("""(() => {
              const p = JSON.parse(localStorage.getItem('silkdesk.display.swap-2'));
              const other = JSON.parse(localStorage.getItem('silkdesk.display.swap-1') || '{}');
              document.getElementById('panel').close();
              return [p.lan,p.lanSize,p.lanCap,p.hud,!!other.lan];
            })()""", session_id)
            if persisted != [True, '1080', 60, 'detail', False]:
                raise RuntimeError(f"LAN profile leaked between displays: {persisted!r}")
            if cdp.evaluate("!!window.__swapLeak", session_id):
                raise RuntimeError("Input escaped during a display or profile change")
            print("LAN offer, live cap, HUD, diagnostics and independent profiles passed")
    finally:
        cdp.evaluate(
            """(() => {
              if (window.__lanFetch) {
                window.fetch = window.__lanFetch;
                RTCPeerConnection.prototype.getStats = window.__lanStats;
                localStorage.removeItem('silkdesk.display.swap-2');
              }
              if (window.__swapOrigCreateDC) {
                RTCPeerConnection.prototype.createDataChannel = window.__swapOrigCreateDC;
                RTCPeerConnection.prototype.setRemoteDescription = window.__swapOrigRemote;
                delete window.__swapOrigRemote;
                delete window.__swapOrigCreateDC;
              }
              localStorage.removeItem('silkdesk.swapCtrlCmd');
              localStorage.removeItem('silkdesk.desktopKeys.v1');
            })()""",
            session_id,
        )


def run_presentation_watchdog_check(cdp: CDPClient, session_id: str) -> None:
    res = cdp.evaluate(
        """(async () => {
          const { createPresentationWatchdog } = await import('/presentation-watchdog.js');
          const canvas = document.createElement('canvas');
          canvas.width = 64;
          canvas.height = 64;
          const ctx = canvas.getContext('2d');
          let tick = 0;
          let drawing = true;
          const draw = () => {
            if (!drawing) return;
            ctx.fillStyle = tick % 2 === 0 ? '#1188ff' : '#ff6622';
            ctx.fillRect(0, 0, 64, 64);
            tick++;
          };
          draw();
          const drawTimer = setInterval(draw, 33);
          const stream = canvas.captureStream(30);
          const video = document.createElement('video');
          video.muted = true;
          video.playsInline = true;
          video.style.cssText = 'position:fixed;width:64px;height:64px;opacity:0.01;pointer-events:none';
          document.body.appendChild(video);

          const waitFor = async (pred, timeoutMs = 3000) => {
            const deadline = performance.now() + timeoutMs;
            while (performance.now() < deadline) {
              if (pred()) return true;
              await new Promise((r) => setTimeout(r, 25));
            }
            return pred();
          };

          let watchdog = null;
          let onPause = null;
          let onPlaying = null;
          try {
            if (typeof video.requestVideoFrameCallback !== 'function') {
              return { error: 'requestVideoFrameCallback missing' };
            }
            video.srcObject = stream;
            await video.play();

            let active = true;
            let decoded = 0;
            let resumeCalls = 0;
            let keyframeCalls = 0;
            let reconnectCalls = 0;
            let srcClearedObserved = false;
            let blockRvfc = false;
            let presented = 0;
            let atRebind = 0;
            let checks = 0;
            const interval = 300;

            const origRvfc = video.requestVideoFrameCallback.bind(video);
            video.requestVideoFrameCallback = (cb) => origRvfc((...args) => {
              if (!blockRvfc) {
                presented++;
                cb(...args);
              }
            });

            const origSrcDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'srcObject');
            Object.defineProperty(video, 'srcObject', {
              configurable: true,
              get() { return origSrcDesc.get.call(this); },
              set(v) {
                if (v === null) srcClearedObserved = true;
                origSrcDesc.set.call(this, v);
              },
            });

            watchdog = createPresentationWatchdog({
              video,
              isSessionActive: () => active,
              readDiag: async () => {
                checks++;
                decoded += 15;
                return { framesDecoded: decoded };
              },
              onResumeVideo: () => {
                resumeCalls++;
                // Resume the producer on the rebind itself. Polling for this
                // moment spent much of the old 80 ms window before the first
                // 30 fps capture and compositor callback could be delivered.
                atRebind = presented;
                drawing = true;
                video.play().catch(() => {});
                draw();
              },
              onRequestKeyframe: () => { keyframeCalls++; },
              onReconnect: () => { reconnectCalls++; },
              checkIntervalMs: interval,
            });
            onPause = () => watchdog.onPause();
            onPlaying = () => watchdog.onPlaying();
            video.addEventListener('pause', onPause);
            video.addEventListener('playing', onPlaying);

            watchdog.start();
            // 1) Healthy playback with live canvas frames must not trigger recovery
            const healthy = await waitFor(() => presented >= 2 && checks >= 2);
            const healthyNoTrigger = healthy && keyframeCalls === 0 && resumeCalls === 0 && reconnectCalls === 0;

            // 2) Stalled presentation triggers Stage 1 rebind; resuming frames recovers rVFC without Stage 2
            drawing = false;
            const stage1Ok = await waitFor(() => keyframeCalls >= 1 && resumeCalls >= 1 && video.srcObject === stream);
            const firstCheck = checks;
            const recovered = await waitFor(() => presented >= atRebind + 2 && checks >= firstCheck + 2);
            const recoveredNoEscalation = recovered && reconnectCalls === 0 && keyframeCalls === 1 &&
              resumeCalls === 1 && video.srcObject === stream && !video.paused;

            // 3) Blocked rVFC escalates from Stage 1 to a single Stage 2 reconnect
            keyframeCalls = 0;
            resumeCalls = 0;
            reconnectCalls = 0;
            blockRvfc = true;
            const stage1Persistent = await waitFor(() => keyframeCalls >= 1 && resumeCalls >= 1 && video.srcObject === stream);
            const stage2Ok = await waitFor(() => reconnectCalls === 1);
            await new Promise((r) => setTimeout(r, interval * 2));
            const boundedReconnect = reconnectCalls === 1 && keyframeCalls === 1 && resumeCalls === 1;

            return {
              healthyNoTrigger,
              srcClearedObserved,
              stage1Ok,
              recoveredNoEscalation,
              stage1Persistent,
              stage2Ok,
              boundedReconnect,
            };
          } finally {
            watchdog?.stop();
            if (onPause) video.removeEventListener('pause', onPause);
            if (onPlaying) video.removeEventListener('playing', onPlaying);
            delete video.requestVideoFrameCallback;
            delete video.srcObject;
            clearInterval(drawTimer);
            video.srcObject = null;
            video.remove();
            for (const track of stream.getTracks()) track.stop();
          }
        })()""",
        session_id,
    )
    if (
        not isinstance(res, dict)
        or res.get("error")
        or not res.get("healthyNoTrigger")
        or not res.get("srcClearedObserved")
        or not res.get("stage1Ok")
        or not res.get("recoveredNoEscalation")
        or not res.get("stage1Persistent")
        or not res.get("stage2Ok")
        or not res.get("boundedReconnect")
    ):
        raise RuntimeError(f"Real-browser presentation watchdog check failed: {res!r}")



def run_mac_keyboard_check(cdp: Any, base_url: str, status_state: dict[str, Any], wait_until: Any) -> None:
    """Use Mac client hints and installed-window CSS with real DOM fullscreen in Chromium."""
    saved = dict(status_state)
    status_state.update(MOCK_STATUS)
    status_state.update(platform="macos", appSwitchAck=1, directLock=True, adaptiveStream=1, vpnPath=True, privacyScreen=True, displays=[
        dict(id=f"mac-{i}", name=f"Mac {i}", width=1920, height=1080, pixelWidth=1920,
             pixelHeight=1080, primary=i == 1, isVirtual=False) for i in (1, 2)
    ])
    target, sid = open_cdp_target(cdp)
    try:
        cdp.call("Page.addScriptToEvaluateOnNewDocument", {"source": """
          Object.defineProperty(navigator, 'platform', {value:'MacIntel'});
          // watchLease retains its clock when the viewer initializes.
          if (location.search === '?tasks=1') {
            const clock = Date.now;
            Date.now = () => clock() + (window.leaseClockOffset || 0);
          }
          // Keep the adaptive ladder independent of the runner's headless screen.
          Object.defineProperty(screen, 'width', {value:1920});
          Object.defineProperty(screen, 'height', {value:1080});
          const match = window.matchMedia.bind(window);
          window.matchMedia = query => query.includes('display-mode: standalone')
            ? match('all') : match(query);
          localStorage.removeItem('silkdesk.desktopKeys.v1');
          localStorage.removeItem('silkdesk.desktopKeys.v2');
          localStorage.setItem('silkdesk.swapCtrlCmd','1');
          const proto = RTCPeerConnection.prototype;
          const create = proto.createDataChannel;
          Object.defineProperty(proto, 'connectionState', {get:()=> 'connected'});
          proto.setRemoteDescription = async function() {
            window.macOffer = true;
            // Deliver a real per-offer video track after a display switch.
            if (location.pathname.endsWith('mac-2')) {
              const canvas = document.createElement('canvas');
              const track = canvas.captureStream(10).getVideoTracks()[0];
              this.ontrack({ track, receiver: {} });
              canvas.getContext('2d').fillRect(0, 0, 10, 10);
              track.requestFrame();
            }
          };
          const origFetch = window.fetch.bind(window);
          window.fetch = (path, options) => {
            if (path.startsWith?.('/api/clipboard?') && options.method === 'POST') {
              window.clipPost = { path, data: JSON.parse(options.body) };
              return new Promise(resolve => {
                window.commitClip = () => resolve(Response.json({ok:true,revision:87}));
              });
            }
            if (path === '/api/offer') window.lastPlan = JSON.parse(options.body);
            if (path === '/api/offer' && window.testInputLoss && ++window.reconnectOffers === 1)
              return Promise.resolve(Response.json({error:'Temporary failure'},{status:503}));
            if (path === '/api/sessions/smoke-1/privacy') {
              const action = JSON.parse(options.body).action;
              if (action === 'state' && window.pausePrivacy) return new Promise(resolve => {
                window.deliverOldPrivacy = () => resolve(Response.json({state:'protected',total:2,covered:2,sole:true,allowed:true}));
              });
              if (action === 'enable') window.coveredDesktops = 2;
              return Promise.resolve(Response.json({
                state: window.coveredDesktops ? 'protected' : 'off', total: 2,
                covered: window.coveredDesktops || 0, allowed: true, sole: true, muteAvailable: true
              }));
            }
            if (path === '/api/session-lease') return Promise.resolve(Response.json({seconds:26,warn:true,id:'one'}));
            if (path === '/api/session-lock' && options.method === 'POST') {
              window.lockSent = true;
              return Promise.resolve(new Response(null,{status:204}));
            }
            if (path === '/api/session-state') return Promise.resolve(Response.json({kind:'temporary',locked:true,id:'one'}));
            if (path === '/api/session-logout') {
              window.logoutSent = options.method === 'POST';
              return Promise.resolve(Response.json({error:'Offline'},{status:503}));
            }
            if (path === '/api/auth') {
              window.unlockOnly = JSON.parse(options.body).unlock === true;
              return Promise.resolve(Response.json({error:'Incorrect passcode.',code:'direct-wrong'},{status:401}));
            }
            return origFetch(path,options);
          };
          window.macFrames = [];
          window.receiptIds = [];
          window.macTexts = [];
          proto.createDataChannel = function(label, opts) {
            if (label !== 'input') return create.call(this,label,opts);
            window.macVideoReady = false;
            return window.macInput = Object.assign(new EventTarget(), {
              label,readyState:'open',bufferedAmount:0,close(){},
              send(data) {
                if (data === 'video-ready') window.macVideoReady = true;
                if (typeof data === 'string') return;
                const b = data instanceof Uint8Array ? data : new Uint8Array(data);
                if (b[0] === 9) {
                  if (b.length !== 6) throw Error('Invalid switch packet');
                  receiptIds.push(new DataView(b.buffer,b.byteOffset).getUint32(2,true));
                  macFrames.push([5,'Tab',b[1]]);
                }
                if (b[0] === 7) macTexts.push(new TextDecoder().decode(b.slice(3)));
                if ([5,6].includes(b[0])) macFrames.push([b[0],new TextDecoder().decode(b.slice(4,4+b[3])),b[1]]);
              },
            });
          };
          window.macChord = code => {
            const stage = document.getElementById('stage');
            stage.focus();
            const send = (type, code, ctrlKey, altKey) => stage.dispatchEvent(new KeyboardEvent(type,
              {code,ctrlKey,altKey,bubbles:true,cancelable:true}));
            send('keydown','ControlLeft',true,false);
            send('keydown','AltRight',true,true);
            send('keydown',code,true,true);
            send('keyup',code,true,true);
            send('keyup','AltRight',true,false);
            send('keyup','ControlLeft',false,false);
          };
        """}, session_id=sid)
        cdp.call("Page.navigate", {"url": f"{base_url}/display/mac-1"}, session_id=sid)
        wait_until(lambda: cdp.evaluate("!!window.macOffer", sid), "Mac keyboard mock did not connect")
        cdp.call("Page.bringToFront", session_id=sid)
        wait_until(lambda: cdp.evaluate("privacyButton.dataset.state === 'off' && !privacyButton.hidden", sid),
                   "Missing privacy control for a capable Mac host")
        cdp.evaluate("""(() => {
          const btn = document.getElementById('clipboardButton');
          if (btn.hidden) throw Error('No clipboard control');
          privacyButton.click();
          if (panelContent.querySelectorAll('button').length !== 3 || !panelContent.querySelector('.macLock'))
            throw Error('Privacy controls should be cover, host audio and Mac lock only');
          if (!document.querySelector('#toolMenu #updateButton') || document.querySelector('#toolbar #updateButton'))
            throw Error('Update control should live in More');
          btn.click();
          panelContent.querySelector('[data-page=files]').click();
          if (!panelContent.querySelector('.clipActions button:enabled')) throw Error('No file actions');
          panelContent.querySelector('[data-page=sync]').click();
          const dir = panelContent.querySelector('select');
          if (dir.value !== 'both' || panelContent.querySelectorAll('input:checked').length !== 4)
            throw Error('Unexpected clipboard defaults');
          dir.value = 'off';
          dir.dispatchEvent(new Event('change'));
          if (panelContent.querySelector('.clipActions button:not(:disabled)')) throw Error('Off still allows transfers');
          dir.value = 'both';
          dir.dispatchEvent(new Event('change'));
          btn.click();
          const stage = document.getElementById('stage');
          stage.focus();
          macFrames.length = 0;
          const send = type => stage.dispatchEvent(new KeyboardEvent(type,
            {code:'KeyV',key:'v',metaKey:true,bubbles:true,cancelable:true}));
          send('keydown');
          const dt = new DataTransfer();
          dt.setData('text/plain','hello 世界');
          dt.setData('text/html','<b onclick="x()">hello 世界</b><img src="https://invalid.invalid/"><script>x()</script>');
          document.activeElement.dispatchEvent(new ClipboardEvent('paste',{clipboardData:dt,bubbles:true,cancelable:true}));
          send('keyup');
        })()""", sid)
        wait_until(lambda: cdp.evaluate("!!window.commitClip", sid), "Mac viewer did not submit native paste")
        cdp.evaluate("""(() => {
          if (macFrames.some(f => f[1] === 'KeyV')) throw Error('Paste before acknowledgment');
          if (!clipPost.path.includes('session=smoke-1') || clipPost.data.html !== '<b>hello 世界</b>' ||
              clipPost.data.text !== 'hello 世界') throw Error('Incorrect HTML or clipboard scope');
          commitClip();
        })()""", sid)
        wait_until(lambda: cdp.evaluate("macFrames.filter(f => f[0] === 5 && f[1] === 'KeyV').length === 1", sid),
                   "Missing confirmed paste")
        # Exercise real DOM File and ClipboardEvent dispatch against the
        # bundled viewer. Only the network and the remote Mac are simulated.
        cdp.evaluate("""(() => {
          const priorFetch = window.fetch;
          window.uploads141 = [];
          window.dest141 = 'folder';
          window.fetch = (url, opts) => {
            if (url.startsWith?.('/api/clipboard/target?session=smoke-1')) {
              return Promise.resolve(Response.json(dest141 === 'folder'
                ? {kind:'folder',label:'Documents',ticket:'opaque'} : {kind:'clipboard'}));
            }
            if (url.startsWith?.('/api/clipboard?') && opts.method === 'POST') {
              window.fileCommit141 = JSON.parse(opts.body);
              return Promise.resolve(Response.json({ok:true,revision:88}));
            }
            return priorFetch(url,opts);
          };
          const original = window.XMLHttpRequest;
          window.XMLHttpRequest = class {
            constructor() { this.upload = {}; this.headers = {}; }
            open(method,url) { this.url = url; }
            setRequestHeader(k,v) { this.headers[k] = v; }
            async send(file) {
              const name = decodeURIComponent(this.headers['X-Relative-Path']);
              const destination = this.headers['X-Destination'];
              const body = await file.text();
              const path = destination === 'folder' ? name : 'tx/' + name;
              uploads141.push({name,body,destination,url:this.url});
              this.status = 200;
              this.responseText = JSON.stringify({name,destination,path,size:file.size});
              this.onload();
            }
          };
          window.restoreUploads141 = () => { window.fetch = priorFetch; window.XMLHttpRequest = original; };
          window.filePaste141 = () => {
            const stage = document.getElementById('stage');
            stage.focus();
            macFrames.length = 0;
            const key = type => stage.dispatchEvent(new KeyboardEvent(type,
              {code:'KeyV',key:'v',metaKey:true,bubbles:true,cancelable:true}));
            key('keydown');
            key('keyup');
            setTimeout(() => {
              const dt = new DataTransfer();
              dt.setData('text/plain','测试.txt');
              dt.items.add(new File(['binary-content'],'测试.txt',{type:'text/plain'}));
              document.activeElement.dispatchEvent(new ClipboardEvent('paste',
                {clipboardData:dt,bubbles:true,cancelable:true}));
            }, 150);
          };
          filePaste141();
        })()""", sid)
        wait_until(lambda: cdp.evaluate("uploads141.length === 1", sid), "Delayed file paste missed")
        cdp.evaluate("""(() => {
          const item = uploads141[0];
          if (!item.url.includes('/api/clipboard/upload?session=smoke-1&ticket=opaque') ||
              item.destination !== 'folder' || item.body !== 'binary-content' || item.name !== '测试.txt' ||
              window.fileCommit141 || macFrames.some(f => f[1] === 'KeyV')) throw Error('Finder paste duplicated or lost bytes');
          dest141 = 'clipboard';
          filePaste141();
        })()""", sid)
        wait_until(lambda: cdp.evaluate("macFrames.some(f => f[0] === 5 && f[1] === 'KeyV')", sid),
                   "No native file paste after clipboard commit")
        cdp.evaluate("""(() => {
          restoreUploads141();
          if (uploads141.length !== 2 || uploads141[1].url.includes('ticket=') ||
              fileCommit141.files?.[0] !== 'tx/测试.txt' ||
              macFrames.filter(f => f[0] === 5 && f[1] === 'KeyV').length !== 1) throw Error('Invalid native file paste');
        })()""", sid)
        cdp.evaluate("macFrames.length = 0", sid)
        cdp.evaluate("Object.defineProperty(navigator, 'onLine', {configurable:true,value:false}); window.dispatchEvent(new Event('offline'))", sid)
        wait_until(lambda: cdp.evaluate("privacyButton.dataset.state === 'off' && !privacyButton.disabled", sid),
                   "Working LAN session was disabled by OS Internet checks")
        cdp.evaluate("delete navigator.onLine; privacyButton.click(); panelContent.querySelector('button').click()", sid)
        wait_until(lambda: cdp.evaluate("privacyButton.dataset.state === 'protected' && privacyButton.textContent.includes('2/2')", sid),
                   "Mac privacy screen did not confirm both desktops")
        if not cdp.evaluate("""(() => {
          window.pausePrivacy = true;
          document.dispatchEvent(new Event('visibilitychange'));
          return privacyButton.dataset.state !== 'protected' && !privacyButton.textContent.includes('2/2');
        })()""", sid):
            raise RuntimeError("Foreground recovery showed cached privacy success")
        wait_until(lambda: cdp.evaluate("!!window.deliverOldPrivacy", sid), "Missing fresh coverage request")
        cdp.evaluate("""window.pausePrivacy = false; window.coveredDesktops = 1;
          macInput.onmessage({data:'privacy-changed'}); window.deliverOldPrivacy()""", sid)
        wait_until(lambda: cdp.evaluate("privacyButton.dataset.state === 'unknown' && !privacyButton.textContent.includes('2/2')", sid),
                   "Partial coverage should cancel the protected status")
        cdp.evaluate("window.coveredDesktops = 2; privacyButton.click()", sid)
        result = cdp.evaluate("""(() => {
          const byId = id => document.getElementById(id);
          if (byId('full').hidden) throw Error('Installed viewer fullscreen hidden');
          byId('keyboardButton').click();
          const rows = Array.from(document.querySelectorAll('[data-record^=screen]'), b=>b.dataset.record);
          if (rows.join() !== 'screen1,screen2') throw Error('Display list: '+rows);
          panelContent.querySelector('[data-page=shortcuts]').click();
          const desktop = document.querySelector('[data-record=desktopLeft]');
          const alternatives = desktop.closest('details');
          alternatives.open = true;
          desktop.click();
          desktop.dispatchEvent(new KeyboardEvent('keydown',{code:'Digit9',ctrlKey:true,altKey:true,bubbles:true,cancelable:true}));
          if (!alternatives.querySelector('[role=status]').textContent.includes('9'))
            throw Error('Missing disconnected display conflict');
          alternatives.open = false;
          const profile = byId('nativeKeys').getAttribute('aria-pressed');
          const shortcut = document.querySelector('[data-record=fullscreen]').textContent;
          const keys = document.querySelector('.keyPreview').textContent;
          if (!keys.includes('Command') || keys.includes('Win')) throw Error(keys);
          for (const id of ['previousApp','spotlight','missionControl']) {
            const box = document.querySelector('[data-enable-action='+id+']');
            if (box.checked) throw Error('Unexpected default: '+id);
            box.click();
          }
          byId('panel').close();
          for (const key of ['KeyA','KeyP','ArrowUp']) macChord(key);
          return [profile,shortcut,macFrames.splice(0)];
        })()""", sid)
        expected = []
        for mod, key, mask in [('MetaLeft','Tab',8), ('MetaLeft','Space',8), ('ControlLeft','ArrowUp',2)]:
            expected.extend([[5,mod,mask],[5,key,mask],[6,key,mask],[6,mod,0]])
        if result != ["true","⌃ ⌥ F",expected]:
            raise RuntimeError(f"Mac profile or direct actions failed: {result!r}")
        frames = cdp.evaluate("""(() => {
          const stage = document.getElementById('stage');
          const key = (type, code, altKey) => stage.dispatchEvent(new KeyboardEvent(type,
              {code,altKey,bubbles:true,cancelable:true}));
          key('keydown','AltLeft',true);
          for (let i = 0; i < 2; i++) {
            key('keydown','Tab',true);
            key('keyup','Tab',true);
          }
          key('keyup','AltLeft',false);
          document.getElementById('remoteApp').click();
          return macFrames.splice(0);
        })()""", sid)
        if frames != [[5,'MetaLeft',8]] + [[5,'Tab',8],[6,'Tab',8]] * 2 + [[6,'MetaLeft',0]] + expected[:4]:
            raise RuntimeError(f"Option+Tab cycling or toolbar shortcut failed: {frames!r}")
        result = cdp.evaluate("""(() => {
          const byId = id => document.getElementById(id);
          const ack = id => macInput.onmessage({data:'app-switch-received:' + id});
          if (new Set(receiptIds).size !== 4) throw Error('Missing switch IDs');
          ack(receiptIds[1]);
          if (byId('remoteApp').dataset.status !== 'appPending') throw Error('Stale switch receipt');
          ack(receiptIds[3]);
          if (byId('remoteApp').dataset.status !== 'appReceived') throw Error('Matching switch receipt');
          byId('keyboardButton').click();
          byId('developerKeys').click();
          if (!byId('panel').querySelector('.keyPreview').textContent.includes('⌘/⌃')) throw Error('Developer');
          byId('nativeKeys').click();
          if (byId('escapeMode').value !== 'always') throw Error('Escape default');
          const select = value => {
            byId('escapeMode').value = value;
            byId('escapeMode').dispatchEvent(new Event('change'));
            if (byId('escapeMode').value !== value) throw Error('Escape policy');
          };
          for (const mode of ['auto','off','always']) select(mode);
          panelContent.querySelector('[data-page=direct]').click();
          const field = byId('localIme');
          field.closest('details').open = true;
          field.dispatchEvent(new CompositionEvent('compositionstart'));
          field.value = '本机输入';
          field.dispatchEvent(new Event('input'));
          field.nextElementSibling.click();
          if (macTexts.length) throw Error('Uncommitted text leaked');
          field.dispatchEvent(new CompositionEvent('compositionend'));
          field.nextElementSibling.click();
          return [macTexts,field.value,macFrames.splice(0)];
        })()""", sid)
        if result != [['本机输入'], '', []]:
            raise RuntimeError(f"Keyboard controls or IME failed: {result!r}")
        cdp.evaluate("macChord('KeyF')", sid, user_gesture=True)
        wait_until(lambda: cdp.evaluate("document.fullscreenElement?.id === 'viewer' && "
                   "['locked','requested','rejected','unavailable'].includes(document.getElementById('keyboardButton').dataset.lock)", sid),
                   "Mac standalone fullscreen did not settle")
        state = cdp.evaluate("document.getElementById('keyboardButton').dataset.lock", sid)
        cdp.evaluate("macChord('Digit2')", sid)
        wait_until(lambda: cdp.evaluate("location.pathname === '/display/mac-2'", sid), "Mac display switch failed")
        if cdp.evaluate("!document.fullscreenElement || macFrames.length !== 0", sid):
            raise RuntimeError(f"Mac fullscreen or modifier leakage: {cdp.evaluate('macFrames',sid)}")
        wait_until(lambda: cdp.evaluate("document.getElementById('screen').videoWidth > 0", sid), "Missing switched video")
        cdp.evaluate("macChord('KeyF')", sid)
        wait_until(lambda: cdp.evaluate("!document.fullscreenElement && !macFrames.length", sid),
                   "Mac fullscreen exit leaked keys")
        # Simulate motion on a jittery VPN. No new offer or input channel on a tier change.
        cdp.evaluate("""(() => {
          if (lastPlan.autoHeight !== 1080 || lastPlan.maxBitrateMbps !== 15 ||
              lastPlan.maxWidth < 1920 || lastPlan.maxHeight < 1080) throw Error('VPN start');
          window.initialInput = macInput;
          window.initialPlan = lastPlan;
          const proto = RTCPeerConnection.prototype, old = proto.getStats, prior = window.fetch;
          window.sampleCount = 0;
          proto.getStats = async () => {
            const i = ++window.sampleCount;
            return new Map([['v',{type:'inbound-rtp',id:'v',kind:'video',timestamp:i*1000,
              packetsReceived:300*i,packetsLost:0,framesReceived:40*i,
              jitter:0.051,jitterBufferDelay:i*4,jitterBufferEmittedCount:i*40}]]);
          };
          window.fetch = (path, opts) => {
            if (path.endsWith('/stats')) return Promise.resolve(Response.json({targetBitrate:5200000}));
            if (path === '/api/sessions/smoke-1/stream') {
              window.newPlan = JSON.parse(opts.body);
              proto.getStats = old;
              window.fetch = prior;
              return Promise.resolve(Response.json({}));
            }
            return prior(path,opts);
          };
        })()""", sid)
        try:
            wait_until(lambda: cdp.evaluate("window.newPlan?.fps === 30 && newPlan.maxBitrateMbps === 8 && "
                       "newPlan.viewSequence === 0 && newPlan.autoHeight === 1080 && initialInput === macInput && "
                       "initialPlan === lastPlan", sid), "Adaptive VPN did not adjust in place", timeout=18)
        except RuntimeError:
            print(cdp.evaluate("[sampleCount, macVideoReady, initialInput===macInput, initialPlan===lastPlan,"
                               "document.visibilityState,window.newPlan]", sid))
            raise
        print("VPN adaptive update preserved the offer and input channel")
        # Closing the reliable input channel alone must trigger recovery
        # even when the peer is still connected. The first new offer fails.
        cdp.evaluate('''(() => {
          window.oldInput = macInput;
          window.macOffer = false;
          window.testInputLoss = true;
          window.reconnectOffers = 0;
          oldInput.readyState = 'closing';
          oldInput.dispatchEvent(new Event('closing'));
          oldInput.readyState = 'closed';
          oldInput.dispatchEvent(new Event('close'));
          if (document.getElementById('inputGap').hidden) throw Error('Input gap not covered');
        })()''', sid)
        wait_until(lambda: cdp.evaluate("macOffer && macVideoReady && reconnectOffers === 2 && oldInput !== macInput && "
                   "document.getElementById('inputGap').hidden", sid), "Input-only reconnect did not recover")
        # Some browsers surface error before (or without) closing/close.
        cdp.evaluate("""(() => {
          window.oldInput = macInput;
          window.macOffer = false;
          oldInput.dispatchEvent(new Event('error'));
          if (document.getElementById('inputGap').hidden) throw Error('Input error not covered');
        })()""", sid)
        wait_until(lambda: cdp.evaluate("macOffer && macVideoReady && reconnectOffers === 3 && oldInput !== macInput && "
                   "document.getElementById('inputGap').hidden", sid), "Input error did not recover")
        cdp.evaluate("oldInput.dispatchEvent(new Event('error')); oldInput.dispatchEvent(new Event('close')); macChord('KeyE')", sid)
        if cdp.evaluate("macFrames.splice(0)", sid) != [[5,'Escape',0],[6,'Escape',0]]:
            raise RuntimeError("Stale input channel affected the replacement")
        wait_until(lambda: cdp.evaluate("!document.getElementById('leaseWarning').hidden && "
                   "!document.getElementById('lockDirect').hidden", sid), "Lease warning missing")
        cdp.evaluate("document.getElementById('full').click()", sid, user_gesture=True)
        wait_until(lambda: cdp.evaluate("document.fullscreenElement?.id === 'viewer'", sid),
                   "Could not enter fullscreen for offline sign-out")
        cdp.evaluate("document.getElementById('lockDirect').click()", sid)
        wait_until(lambda: cdp.evaluate("!!window.lockSent && document.getElementById('lockedScreen').open && "
                   "document.getElementById('screen').srcObject === null && document.activeElement.id === 'lockCode'", sid),
                   "Manual lock did not clear video or focus passcode")
        if not cdp.evaluate("""(() => {
            const r = document.getElementById('lockedScreen').getBoundingClientRect();
            return Math.abs(r.x + r.width / 2 - innerWidth / 2) < 2 &&
                   Math.abs(r.y + r.height / 2 - innerHeight / 2) < 2;
        })()""", sid):
            raise RuntimeError("Lock dialog was not centered")
        cdp.evaluate("document.getElementById('lockCode').value = '0000'; document.getElementById('lockForm').requestSubmit()", sid)
        wait_until(lambda: cdp.evaluate("document.getElementById('lockedScreen').open && "
                   "!document.getElementById('lockCode').value && !!document.getElementById('lockError').textContent", sid),
                   "Failed passcode did not keep session locked")
        if not cdp.evaluate("window.unlockOnly && document.getElementById('lockHint').textContent.includes('8')", sid):
            raise RuntimeError("Temporary session did not use scoped unlock")
        cdp.evaluate("document.getElementById('lockLeave').click()", sid)
        wait_until(lambda: cdp.evaluate("!!window.logoutSent && document.getElementById('lockedScreen').open && "
                   "!!document.fullscreenElement && document.getElementById('lockLocal').getClientRects().length > 0", sid),
                   "Sign out failure opened the session or missed the server")
        cdp.evaluate("window.confirm = () => (window.localConfirmed = true); "
                     "document.getElementById('lockLocal').click()", sid, user_gesture=True)
        wait_until(lambda: cdp.evaluate("window.localConfirmed && !document.fullscreenElement && "
                   "!document.getElementById('lockedScreen').open && !document.getElementById('authForm').hidden && "
                   "!!document.getElementById('authError').textContent", sid),
                   "Local exit must return to sign-in and warn that host logout was not confirmed")
        if not cdp.evaluate("""(async () => {
          const prior = window.fetch;
          let resumed = false;
          window.fetch = (url, opts) => {
            if (['/api/status','/api/offer','/api/session-state'].includes(url)) resumed = true;
            return prior(url, opts);
          };
          window.dispatchEvent(new PageTransitionEvent('pageshow', {persisted:true}));
          window.dispatchEvent(new PopStateEvent('popstate'));
          window.dispatchEvent(new Event('online'));
          await new Promise(done => setTimeout(done, 0));
          return !resumed && !document.getElementById('authForm').hidden && !document.getElementById('screen').srcObject;
        })()""", sid):
            raise RuntimeError("History navigation restored the previous login after local exit")
        print("Direct login warning, manual lock, video shutdown, scoped unlock and logout passed")
        status_state.update(transferProtocol=1, directLoginID="one")
        cdp.call("Page.navigate", {"url": f"{base_url}/display/mac-1?tasks=1"}, session_id=sid)
        wait_until(lambda: cdp.evaluate("location.search === '?tasks=1' && !!window.macOffer && "
                   "!document.getElementById('lockDirect').hidden", sid), "Missing task viewer")
        cdp.evaluate("""(() => {
          const prior = window.fetch;
          const t = window.transfer150 = {chunks: [], auth: 0, finished: 0, created: 0, resume: 0};
          const login = () => ['one','two','three','four'][t.auth];
          window.fetch = async (url, opts) => {
            if (url.startsWith('/api/clipboard/target?')) return Response.json({kind:'folder',ticket:'opaque',label:'Folder'});
            if (url === '/api/session-lock' && opts.method === 'POST') {
              t.locked = true;
              return new Response(null,{status:204});
            }
            if (url === '/api/session-state') {
              if (t.holdProbe) {
                t.holdProbe = false;
                t.oldSignal = opts.signal;
                // Deliberately settle even after cancellation to test the stale response guard.
                return new Promise(done => { t.releaseProbe = () => done(Response.json({}, {status:401})); });
              }
              if (t.offline) throw new TypeError('Failed to fetch');
              return Response.json({kind:'fixed',locked:t.locked,id:login(),unlockAttempt:t.attempt});
            }
            if (url === '/api/session-lease') {
              if (t.stale) {
                t.offlineProbe = true;
                throw new TypeError('Offline after tab suspension');
              }
              return Response.json({seconds:600,id:login()});
            }
            if (url === '/api/auth') {
              t.auth++;
              t.locked = false;
              t.attempt = JSON.parse(opts.body).unlockAttempt;
              if (t.auth >= 2) return new Response(null,{status:204});
              t.offline = true;
              throw new TypeError('Lost unlock response');
            }
            if (!url.startsWith('/api/transfers/v1/')) return prior(url,opts);
            const op = url.split('?')[0].split('/').pop();
            const proof = opts.headers['X-Transfer-Key'];
            if (!proof || url.includes(proof)) throw Error('Invalid task headers');
            if (op === 'create') {
              t.created++;
              t.key = proof;
              if (JSON.parse(opts.body).ticket !== 'opaque') throw Error('Missing Finder grant');
              return Response.json({count:0,sealed:false});
            }
            if (op === 'resume') {
              if (opts.headers['X-Login-ID'] !== 'two' || proof !== t.key) throw Error('Missing rotation');
              t.key = opts.headers['X-Transfer-Next'];
              t.resume++;
            }
            if (op === 'chunk') {
              if (proof !== t.key) throw Error('Stale task key');
              t.chunks.push(+opts.headers['X-Transfer-Offset']);
              t.offset = opts.body.byteLength;
              t.chain = opts.headers['X-Transfer-Chain'];
              return new Promise((resolve,reject) => { t.drop = () => reject(new TypeError('lost acknowledgement')); });
            }
            if (op === 'finish') t.finished++;
            return Response.json({count:1,sealed:op!=='manifest',offset:t.offset,chain:t.chain,done:op==='complete'});
          };
          const stage = document.getElementById('stage');
          stage.focus();
          for (const type of ['keydown','keyup']) stage.dispatchEvent(new KeyboardEvent(type,
            {code:'KeyV',key:'v',metaKey:true,bubbles:true,cancelable:true}));
          const dt = new DataTransfer();
          dt.items.add(new File(['transfer-bytes'],'private-name.bin'));
          document.activeElement.dispatchEvent(new ClipboardEvent('paste',{clipboardData:dt,bubbles:true,cancelable:true}));
        })()""", sid)
        wait_until(lambda: cdp.evaluate("!!transfer150.drop", sid), "Task upload did not start")
        cdp.evaluate("macChord('Digit2')", sid)
        wait_until(lambda: cdp.evaluate("location.pathname.endsWith('mac-2') && macVideoReady", sid),
                   "Task screen switch did not reconnect")
        # Real DOM fullscreen, with independent Keyboard Lock to avoid an OS permission prompt.
        cdp.evaluate("""(() => {
          const t = transfer150;
          t.beforeLock = macInput;
          t.exits = 0;
          t.lockRequests = 0;
          document.addEventListener('fullscreenchange', () => { if (!document.fullscreenElement) t.exits++; });
          Object.defineProperty(navigator, 'keyboard', {configurable:true, value:{
            async lock() { t.lockRequests++; t.captured = true; }, unlock() { t.captured = false; }
          }});
          document.getElementById('full').click();
        })()""", sid, user_gesture=True)
        wait_until(lambda: cdp.evaluate("document.fullscreenElement?.id === 'viewer' && transfer150.captured", sid),
                   "Task viewer did not capture the keyboard in fullscreen")
        # Resume after longer than the verification window. A focus listener
        # must not re-request capture before the overdue lease is checked.
        cdp.evaluate("""(() => {
          window.dispatchEvent(new Event('blur'));
          transfer150.beforeWake = transfer150.lockRequests;
          transfer150.stale = true;
          try {
            window.leaseClockOffset = 20000;
            window.dispatchEvent(new Event('focus'));
          } finally { window.leaseClockOffset = 0; }
        })()""", sid)
        wait_until(lambda: cdp.evaluate("document.getElementById('leaseGuard').open && !transfer150.captured && "
                   "transfer150.offlineProbe && transfer150.lockRequests === transfer150.beforeWake && "
                   "document.getElementById('leaseExitFullscreen').getClientRects().length > 0 && "
                   "document.getElementById('screen').style.visibility === 'hidden'", sid),
                   lambda: "Stale fullscreen lease: " + str(cdp.evaluate("""({
                     guard: document.getElementById('leaseGuard').open, captured: transfer150.captured,
                     before: transfer150.beforeWake, after: transfer150.lockRequests,
                     offlineProbe: !!transfer150.offlineProbe, fullscreen: document.fullscreenElement?.id,
                     exitVisible: !!document.getElementById('leaseExitFullscreen').getClientRects().length,
                     visibility: document.getElementById('screen').style.visibility
                   })""", sid)))
        cdp.evaluate("transfer150.stale = false; document.getElementById('leaseRetry').click()", sid)
        wait_until(lambda: cdp.evaluate("!document.getElementById('leaseGuard').open && transfer150.captured && "
                   "macInput === transfer150.beforeLock && !transfer150.exits", sid),
                   "Verified lease did not resume the same fullscreen channel")
        cdp.evaluate("document.getElementById('lockDirect').click()", sid)
        wait_until(lambda: cdp.evaluate("document.activeElement.id === 'lockCode' && "
                   "!document.getElementById('lockTransfers').hidden && !document.getElementById('lockedScreen')"
                   ".textContent.includes('private-name')", sid), "Lock must show only aggregate progress")
        if not cdp.evaluate("document.fullscreenElement?.id === 'viewer' && !transfer150.captured && "
                            "document.getElementById('lockExitFullscreen').getClientRects().length > 0", sid):
            raise RuntimeError("Lock should release keyboard capture and keep the fullscreen exit accessible")
        for kind in ("keyDown", "keyUp"):
            cdp.call("Input.dispatchKeyEvent", {"type": kind, "code": "KeyJ", "key": "j", "windowsVirtualKeyCode": 74,
                     "text": "j" if kind == "keyDown" else ""}, session_id=sid)
        if not cdp.evaluate("document.getElementById('lockCode').value === 'j' && "
                            "!macFrames.some(f => f[1] === 'KeyJ') && !macTexts.length", sid):
            raise RuntimeError("Lock screen did not isolate local passcode input")
        cdp.evaluate("transfer150.drop()", sid)
        status_state.update(directLoginID="two")
        cdp.evaluate("document.getElementById('lockCode').value='fixture'; document.getElementById('lockForm').requestSubmit()", sid)
        wait_until(lambda: cdp.evaluate("!document.getElementById('lockReconnect').hidden && "
                   "document.getElementById('lockedScreen').open && !document.getElementById('lockCode').value", sid),
                   "Missing recovery controls after network loss")
        cdp.evaluate("transfer150.offline=false; window.dispatchEvent(new Event('online'))", sid)
        wait_until(lambda: cdp.evaluate("window.transfer150?.finished === 1 && !document.getElementById('lockedScreen').open",
                   sid), "No in-page completion after unlock")
        if not cdp.evaluate("transfer150.auth === 1 && transfer150.created === 1 && transfer150.resume === 1 && "
                            "transfer150.chunks.join(',') === '0' && !macFrames.some(f=>f[1]==='KeyV')", sid):
            raise RuntimeError("Duplicate write, session or paste after unlock")
        print("Chromium file task, screen switch, lock, lost acknowledgement and in-place resume passed")
        wait_until(lambda: cdp.evaluate("macInput !== transfer150.beforeLock && macVideoReady && transfer150.captured && "
                   "document.fullscreenElement?.id === 'viewer' && !transfer150.exits && location.pathname.endsWith('mac-2')",
                   sid), "Unlock did not resume capture on the same fullscreen display")
        cdp.evaluate("transfer150.beforeLock = macInput; transfer150.locked = transfer150.offline = true; "
                     "window.dispatchEvent(new Event('silkdesk:locked'))", sid)
        wait_until(lambda: cdp.evaluate("!document.getElementById('lockReconnect').hidden && "
                   "document.fullscreenElement?.id === 'viewer' && !transfer150.captured", sid),
                   "Host-initiated offline lock exited fullscreen")
        # Advance past the 30-second recovery window, then hang a background check.
        cdp.evaluate("""(async () => {
          window.leaseClockOffset = 35000;
          window.dispatchEvent(new Event('online'));
          await new Promise(done => setTimeout(done, 0));
          transfer150.offline = false;
          transfer150.holdProbe = true;
          window.dispatchEvent(new Event('online'));
        })()""", sid)
        wait_until(lambda: cdp.evaluate("!!transfer150.releaseProbe", sid), "Background status check did not start")
        cdp.evaluate("document.getElementById('lockReconnect').click()", sid, user_gesture=True)
        wait_until(lambda: cdp.evaluate("document.activeElement.id === 'lockCode' && !transfer150.captured && "
                   "document.fullscreenElement?.id === 'viewer' && transfer150.oldSignal.aborted", sid),
                   "Manual reconnect did not supersede the hung status check", timeout=3)
        if not cdp.evaluate("""(async () => {
          window.leaseClockOffset = 0;
          transfer150.releaseProbe();
          await new Promise(done => setTimeout(done, 0));
          return document.activeElement.id === 'lockCode' && !document.getElementById('lockForm').hidden &&
                 document.fullscreenElement?.id === 'viewer' && !transfer150.captured && transfer150.auth === 1;
        })()""", sid):
            raise RuntimeError("Late 401 from a superseded probe disturbed the recovered fullscreen lock")
        status_state.update(directLoginID="three")
        cdp.evaluate("document.getElementById('lockCode').value='fixture'; document.getElementById('lockForm').requestSubmit()", sid)
        wait_until(lambda: cdp.evaluate("macInput !== transfer150.beforeLock && macVideoReady && transfer150.captured && "
                   "!document.getElementById('lockedScreen').open && document.fullscreenElement?.id === 'viewer' && "
                   "!transfer150.exits && transfer150.auth === 2 && location.pathname.endsWith('mac-2')", sid),
                   "Long lock did not unlock in place on the second display")
        if cdp.evaluate("macFrames.length=0; macChord('KeyE'); macFrames.splice(0)", sid) != [[5,'Escape',0],[6,'Escape',0]]:
            raise RuntimeError("Remote input did not recover on the second display")
        print("Chromium offline local exit and long fullscreen lock recovery passed")
        cdp.evaluate("transfer150.beforeLock = macInput; transfer150.locked = true; "
                     "window.dispatchEvent(new Event('silkdesk:locked'))", sid)
        wait_until(lambda: cdp.evaluate("document.activeElement.id === 'lockCode' && !transfer150.captured && "
                   "document.fullscreenElement?.id === 'viewer'", sid), "Host-initiated lock exited fullscreen")
        cdp.evaluate("document.getElementById('lockExitFullscreen').click()", sid, user_gesture=True)
        wait_until(lambda: cdp.evaluate("transfer150.exits === 1 && !document.fullscreenElement && "
                   "document.getElementById('lockedScreen').open", sid), "Explicit exit must preserve the lock")
        status_state.update(directLoginID="four")
        cdp.evaluate("document.getElementById('lockCode').value='fixture'; document.getElementById('lockForm').requestSubmit()", sid)
        wait_until(lambda: cdp.evaluate("macInput !== transfer150.beforeLock && macVideoReady && "
                   "!document.getElementById('lockedScreen').open && !document.fullscreenElement && !transfer150.captured",
                   sid), "Unlock ignored an explicit fullscreen exit")
        cdp.evaluate("document.getElementById('full').click()", sid, user_gesture=True)
        wait_until(lambda: cdp.evaluate("!!document.fullscreenElement && transfer150.captured", sid),
                   "Manual fullscreen re-entry failed")
        # A different login after the lock must end the old fullscreen session.
        cdp.evaluate("transfer150.auth = 0; window.dispatchEvent(new Event('silkdesk:locked'))", sid)
        wait_until(lambda: cdp.evaluate("document.getElementById('lockedScreen').open && "
                   "document.getElementById('lockForm').hidden && !document.fullscreenElement && !transfer150.captured",
                   sid), "Replaced login inherited the fullscreen session")
        print("Chromium fullscreen lock, passcode isolation, unlock capture and explicit exit passed")
        print(f"Mac viewer emulation passed: standalone fullscreen ({state}), shortcuts and display switch")
    finally:
        close_cdp_target(cdp, target, sid)
        status_state.clear()
        status_state.update(saved)
