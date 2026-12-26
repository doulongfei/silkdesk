import { setReliableChannelCloseHandler } from './input-sender.js';
import { canSwapCtrlCmd, isClipboardShortcut, isMetaCode, modifierBits } from './input-soft-keyboard.js';
import { mappedKey, mappedFlags, readKeys, saveKeys } from './desktop-keys.js';
import { keyboardClient, desktopLayout } from './keyboard-client.js';
import { keyboardState } from './keyboard-state.js';
import { keyboardRouter } from './keyboard-router.js';
import { installTouchInput } from './input-touch.js';
import { extractClipboardData } from './transfer-clipboard.js';

export { inputSender } from './input-sender.js';
export { canSwapCtrlCmd };

const buttonBits = [1, 4, 2, 8, 16];
const clamp = (n) => Math.max(0, Math.min(1, n));

export function installInput({ stage, zoom, touchViewer, touchCursor, softKeyboard, send, cancelPending, mode, getHost, getDisplay, runShortcut, inputPaused = () => false, switchingView = () => false, isKeyboardLocked = () => false, getSwapCtrlCmd, setSwapCtrlCmd, onBeforePaste, onRemoteClipboardAction, pasteTimeoutMs = 10000 }) {
  const rawTransmit = send;
  let wireButtons = 0;
  let flushPendingTapRef = null;
  function transmit(event) {
    const ok = rawTransmit(event);
    if (event?.type === 'pointer') {
      if (ok === false) {
        if (event.action === 'down' || event.action === 'up') wireButtons = 0;
      } else if (event.action === 'down') {
        wireButtons |= buttonBits[event.button] || 0;
      } else if (event.action === 'up') {
        wireButtons &= ~(buttonBits[event.button] || 0);
      }
    }
    return ok;
  }
  let pendingInput = null;
  let inputGeneration = 0;
  let queuedMove = null;
  const queuedTaps = [];
  function enqueue(command) {
    if (!pendingInput) {
      const result = command();
      if (!result?.then) return result;
      pendingInput = result;
    } else {
      const generation = inputGeneration;
      pendingInput = pendingInput.then(() => {
        if (generation === inputGeneration) return command();
      });
    }
    const tail = pendingInput;
    tail.finally(() => { if (pendingInput === tail) pendingInput = null; });
  }
  function commitTap(tap, emitTap) {
    if (!tap) return;
    if (!pendingInput) {
      emitTap(tap, false);
      return;
    }
    queuedTaps.push({ tap, emitTap });
    enqueue(() => {
      const idx = queuedTaps.findIndex((entry) => entry.tap === tap);
      if (idx >= 0) queuedTaps.splice(idx, 1);
      emitTap(tap, true);
    });
  }
  send = (event) => {
    if (event?.type === 'key' || event?.type === 'text') flushPendingTapRef?.();
    if (pendingInput && event.type === 'pointer' && event.action === 'move') {
      if (
        queuedMove &&
        queuedMove.event.buttons === event.buttons &&
        queuedMove.event.modifiers === event.modifiers
      ) {
        queuedMove.event = event;
      } else {
        const slot = { event };
        queuedMove = slot;
        enqueue(() => {
          if (queuedMove === slot) queuedMove = null;
          transmit(slot.event);
        });
      }
      return;
    }
    queuedMove = null;
    enqueue(() => transmit(event));
  };
  const activePasteControllers = new Set();
  function paste(command, payloadPromise, onCancel, options = {}) {
    flushPendingTapRef?.();
    const generation = inputGeneration;
    const prev = pendingInput;
    const controller = new AbortController();
    activePasteControllers.add(controller);
    const ready = (async () => {
      if (prev) await prev;
      const payload = payloadPromise ? await payloadPromise : undefined;
      if (generation !== inputGeneration || controller.signal.aborted) return { cancelled: true };
      return payload;
    })();
    let resetTimer = null;
    // Once a Finder job owns its destination it no longer needs a keyboard
    // gesture. Let pointer input and modifier releases continue during upload.
    let releaseInput;
    const consumed = new Promise(resolve => { releaseInput = () => resolve({ handled: true }); });
    let syncPromise;
    try {
      syncPromise = Promise.resolve(
        onBeforePaste(ready, { ...options, signal: controller.signal, releaseInput, keepAlive: () => resetTimer?.() }),
      ).catch(() => false);
    } catch {
      syncPromise = Promise.resolve(false);
    }
    enqueue(async () => {
      let timer = null;
      let onAbort = null;
      try {
        await ready;
        let proceed;
        if (controller.signal.aborted) {
          proceed = false;
        } else {
          const raceAbort = new Promise((resolve) => {
            onAbort = () => resolve(false);
            controller.signal.addEventListener('abort', onAbort, { once: true });
            const armTimer = () => {
              if (timer) clearTimeout(timer);
              if (pasteTimeoutMs > 0 && !controller.signal.aborted) {
                timer = setTimeout(() => {
                  controller.abort('timeout');
                  resolve(false);
                }, pasteTimeoutMs);
              }
            };
            resetTimer = armTimer;
            armTimer();
          });
          proceed = await Promise.race([syncPromise.catch(() => false), raceAbort, consumed]);
        }
        if (generation === inputGeneration && !controller.signal.aborted && proceed !== false && !proceed?.handled) command();
        else if (generation === inputGeneration) onCancel?.();
      } finally {
        resetTimer = null;
        if (timer) clearTimeout(timer);
        if (onAbort) controller.signal.removeEventListener('abort', onAbort);
        activePasteControllers.delete(controller);
      }
    });
  }
  const client = keyboardClient();
  const { apple: isAppleClient, mac: isMacClient } = client;
  let pasteCatcher = null;
  let capturingPaste = false;
  if (typeof document.createElement === 'function' && typeof stage.append === 'function') {
    pasteCatcher = document.createElement('div');
    pasteCatcher.tabIndex = -1;
    pasteCatcher.contentEditable = 'true';
    pasteCatcher.spellcheck = false;
    pasteCatcher.setAttribute?.('aria-hidden', 'true');
    pasteCatcher.style.cssText =
      'position:fixed;left:-9999px;top:0;width:1px;height:1px;opacity:0;overflow:hidden;pointer-events:none;font-size:16px;user-select:text;-webkit-user-select:text;';
    pasteCatcher.addEventListener?.('blur', () => {
      if (!capturingPaste) return;
      capturingPaste = false;
      pasteCatcher.textContent = '';
      releaseAll();
    });
    stage.append(pasteCatcher);
  }
  function restoreFromPasteCatcher() {
    if (!capturingPaste) return;
    capturingPaste = false;
    if (pasteCatcher) {
      pasteCatcher.textContent = '';
      if (document.activeElement === pasteCatcher) {
        stage.focus({ preventScroll: true });
      }
    }
  }
  let pendingPaste = null;
  function clearPendingPaste() {
    restoreFromPasteCatcher();
    if (!pendingPaste) return;
    const entry = pendingPaste;
    pendingPaste = null;
    clearTimeout(entry.timer);
    entry.resolve(undefined);
  }
  const state = {
    pos: { x: 0.5, y: 0.5 },
    buttons: 0,
    latched: new Set(),
  };
  let lastClick = { button: -1, count: 0 };
  const keyboard = keyboardState(key);
  const { held, wireHeld, physicalToWire } = keyboard;
  const resolvedCodes = new Map();
  const metaChordKeys = new Set();
  const pendingModReleases = new Map();
  const { latched } = state;
  const desktopKeys = readKeys(client.mac);
  const layout = desktopLayout(client, desktopKeys, getSwapCtrlCmd, setSwapCtrlCmd);
  const useDesktopKeys = () => !touchViewer && !client.mobile && getHost?.()?.platform === 'macos';
  const swapEnabled = () => useDesktopKeys() ? layout.swapped() :
    Boolean(getSwapCtrlCmd?.() && canSwapCtrlCmd(getHost?.()?.platform, touchViewer));
  const router = keyboardRouter({
    state: keyboard, keys: desktopKeys, client, desktop: useDesktopKeys,
    host: getHost, display: getDisplay, locked: isKeyboardLocked, runShortcut,
    panelOpen: () => panelEl?.open, releaseAll, releaseModifiers, keyTap, swap:swapEnabled,
    cancelSwitch(code) {
      keyboard.flush(true);
      enqueue(() => {
        for (const wire of [...wireHeld]) {
          if (modifierBits[wire] && !isMetaCode(wire)) emitKey('up', wire);
        }
        emitKey('down', code);
        emitKey('up', code);
      });
    },
    sendText: text => send({ type:'text', text }),
  });
  const mapWireCode = code => mappedKey(code, router.mapping(), swapEnabled());
  const hasPhysicalMeta = () => held.has('MetaLeft') || held.has('MetaRight');
  const hasPhysicalControl = () =>
    held.has('ControlLeft') || held.has('ControlRight') ||
    latched.has('ControlLeft') || latched.has('ControlRight');
  function flushMetaChordKeys(mods) {
    if (!metaChordKeys.size) return;
    const codes = [...metaChordKeys];
    metaChordKeys.clear();
    for (const code of codes) {
      held.delete(code);
      key('up', code, mods, false);
    }
  }
  let onModifiersChange = null;
  function wireModMask() {
    let mask = 0;
    for (const code of wireHeld) mask |= modifierBits[code] || 0;
    return mask;
  }
  function emitKey(action, code, flags = 0, repeat = false) {
    if (!code || code === 'Unidentified') return false;
    const bit = modifierBits[code] || 0;
    const caps = flags & 16;
    if (action === 'up') {
      if (!wireHeld.has(code)) return false;
      wireHeld.delete(code);
      const outMods = wireModMask() | caps;
      const ok = transmit({ type: 'key', action: 'up', code, modifiers: outMods, repeat: false });
      if (ok === false) {
        wireHeld.clear();
        return false;
      }
      return true;
    }
    const outMods = (bit ? (wireModMask() | bit) : (wireModMask() | (flags & 0x0f))) | caps;
    const ok = transmit({ type: 'key', action: 'down', code, modifiers: outMods, repeat: Boolean(repeat) });
    if (ok === false) {
      wireHeld.clear();
      return false;
    }
    wireHeld.add(code);
    return true;
  }
  function rawEventModifiers(event) {
    return (
      (event?.shiftKey ? 1 : 0) |
      (event?.ctrlKey ? 2 : 0) |
      (event?.altKey ? 4 : 0) |
      (event?.metaKey ? 8 : 0) |
      (event?.getModifierState?.('CapsLock') ? 16 : 0)
    );
  }
  function modifiers(event) {
    if (event) keyboard.flush();
    let flags = eventModifiers(event);
    for (const code of latched) flags |= modifierBits[code];
    return flags;
  }
  function eventModifiers(event) {
    return mappedFlags(router.flags(rawEventModifiers(event)), held, router.mapping(), swapEnabled());
  }
  function key(action, code, flags = 0, repeat = false) {
    flushPendingTapRef?.();
    queuedMove = null;
    enqueue(() => emitKey(action, code, flags, repeat));
  }
  function consumeLatched() {
    if (!latched.size) return [];
    const codes = [...latched];
    latched.clear();
    for (const c of codes) pendingModReleases.set(c, (pendingModReleases.get(c) || 0) + 1);
    onModifiersChange?.();
    return codes;
  }
  function releaseLatchedCodes(codes, emit) {
    const active = [];
    for (const c of codes) {
      const n = pendingModReleases.get(c) || 0;
      if (!n) continue;
      if (n === 1) pendingModReleases.delete(c);
      else pendingModReleases.set(c, n - 1);
      if (!held.has(c)) active.push(c);
    }
    for (const c of active) {
      emit('up', c, 0);
    }
  }
  function clearLatched() {
    const codes = consumeLatched();
    if (!codes.length) return;
    releaseLatchedCodes(codes, (action, code, flags) => key(action, code, flags));
  }
  function keyTap(code) {
    key('down', code, 0);
    key('up', code, 0);
    if (latched.size && !modifierBits[code]) clearLatched();
  }
  function toggleModifier(code) {
    if (!modifierBits[code]) return;
    if (latched.has(code)) {
      latched.delete(code);
      if (!held.has(code)) key('up', code, 0);
    } else {
      latched.add(code);
      key('down', code, 0);
    }
    onModifiersChange?.();
  }
  function pointAt(clientX, clientY, crop = false) {
    const frame = zoom.frame;
    if (!frame) return null;
    const { viewport } = zoom;
    if (!crop && (clientX < viewport.left || clientX >= viewport.left + viewport.width ||
                  clientY < viewport.top || clientY >= viewport.top + viewport.height)) return null;
    if (!crop && (clientX < frame.left || clientX > frame.left + frame.width ||
                  clientY < frame.top || clientY > frame.top + frame.height)) return null;
    const x = (clientX - frame.left) / Math.max(1, frame.width - 1),
      y = (clientY - frame.top) / Math.max(1, frame.height - 1);
    return { x: clamp(x), y: clamp(y) };
  }
  function pointer(action, button, flags = 0, detail = 0, direct = false) {
    if (action === 'down') {
      const now = performance.now();
      const frame = zoom.frame;
      const adjacent =
        frame &&
        Math.abs(lastClick.x - state.pos.x) * frame.width < 5 &&
        Math.abs(lastClick.y - state.pos.y) * frame.height < 5;
      const count =
        detail ||
        (lastClick.button === button && now - lastClick.at < 480 && adjacent
          ? Math.min(3, lastClick.count + 1)
          : 1);
      lastClick = { ...state.pos, button, count, at: now };
      state.buttons |= buttonBits[button];
    } else if (action === 'up') {
      state.buttons &= ~buttonBits[button];
    }
    const event = {
      type: 'pointer',
      action,
      ...state.pos,
      button,
      buttons: state.buttons,
      clickCount: detail || lastClick.count || 1,
      modifiers: flags,
    };
    if (direct) transmit(event);
    else send(event);
    renderCursor();
  }

  function reconcileButtons(event) {
    if (!state.buttons || typeof event.buttons !== 'number' || isTouchGestureActive()) return;
    const stale = state.buttons & ~event.buttons;
    if (!stale) return;
    const mods = modifiers(event);
    for (let button = 0; button < buttonBits.length; button++) {
      if (stale & buttonBits[button]) pointer('up', button, mods);
    }
  }

  stage.addEventListener('mousedown', (event) => {
    reconcileButtons(event);
    if (event.button === 3 || event.button === 4) event.preventDefault();
    const p = pointAt(event.clientX, event.clientY);
    if (!p || !buttonBits[event.button]) return;
    event.preventDefault();
    stage.focus({ preventScroll: true });
    state.pos = p;
    if (!state.buttons) router.resumePointer(event);
    pointer('down', event.button, modifiers(event), event.detail);
  });
  window.addEventListener('mousemove', (event) => {
    updateHudAvoidance(event.clientX, event.clientY);
    reconcileButtons(event);
    if (!state.buttons && !stage.contains(event.target)) return;
    const p = pointAt(event.clientX, event.clientY, Boolean(state.buttons));
    if (!p) return;
    state.pos = p;
    // Physical flags can outlive a consumed fullscreen/display chord. For
    // passive hover, only advertise modifiers already pressed on the Mac.
    const flags = !state.buttons && useDesktopKeys()
      ? wireModMask() | (rawEventModifiers(event) & 16) | modifiers()
      : modifiers(event);
    pointer('move', 0, flags);
  });
  document.addEventListener('mouseleave', () => clearHudAvoidance());
  window.addEventListener('mouseup', (event) => {
    const bit = buttonBits[event.button];
    if (!bit || !(state.buttons & bit)) {
      if ((event.button === 3 || event.button === 4) && (event.target === stage || stage.contains(event.target))) {
        event.preventDefault();
      }
      return;
    }
    event.preventDefault();
    state.pos = pointAt(event.clientX, event.clientY, true) || state.pos;
    pointer('up', event.button, modifiers(event), event.detail);
  });
  stage.addEventListener('auxclick', (event) => {
    if (event.button === 3 || event.button === 4) event.preventDefault();
  });
  stage.addEventListener('contextmenu', (event) => event.preventDefault());
  let pinch, pinchTimer;
  function changePinch(point, amount) {
    if (!pinch) send({ type: 'magnify', phase: 'begin', ...point, amount: 0 });
    pinch = point;
    if (amount && Number.isFinite(amount)) send({ type: 'magnify', phase: 'change', ...point, amount });
  }
  function endPinch() {
    if (pinch) send({ type: 'magnify', phase: 'end', ...pinch, amount: 0 });
    pinch = null;
    clearTimeout(pinchTimer);
  }

  // Convert cumulative gesture scale to incremental delta.
  let scale = 1;
  stage.addEventListener('gesturestart', (event) => {
    event.preventDefault();
    if (isTouchGestureActive()) return;
    const point = pointAt(event.clientX, event.clientY);
    if (!point) return;
    scale = 1;
    changePinch(point, 0);
  });
  stage.addEventListener('gesturechange', (event) => {
    event.preventDefault();
    if (isTouchGestureActive() || !pinch) return;
    changePinch(pointAt(event.clientX, event.clientY, true) || pinch, event.scale / scale - 1);
    scale = event.scale;
  });
  stage.addEventListener('gestureend', (event) => {
    event.preventDefault();
    if (!pinch) return;
    endPinch();
  });

  stage.addEventListener(
    'wheel',
    (event) => {
      if (event.defaultPrevented) return;
      if (event.ctrlKey) event.preventDefault();
      const p = pointAt(event.clientX, event.clientY);
      if (!p) return;
      event.preventDefault();
      const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? stage.clientHeight : 1;
      if (!state.buttons) router.resumePointer(event);
      const isPinchWheel =
        event.ctrlKey &&
        !event.deltaMode &&
        !hasPhysicalControl() &&
        !(event.altKey && held.has('AltRight'));
      if (isPinchWheel) {
        const rawExp = (-event.deltaY * unit) / 100;
        const exp = Number.isFinite(rawExp) ? Math.max(-4, Math.min(4, rawExp)) : 0;
        changePinch(p, Math.expm1(exp));
        clearTimeout(pinchTimer);
        pinchTimer = setTimeout(endPinch, 120);
        return;
      }
      if (pinch) endPinch();
      send({
        type: 'wheel',
        ...p,
        dx: event.deltaX * unit,
        dy: event.deltaY * unit,
        modifiers: modifiers(event),
      });
    },
    { passive: false },
  );

  const hangulDegradedKeys = new Set(['', 'HangulMode', 'Process', 'Unidentified', 'Alt', 'AltGraph']);
  const hangulDegradedKeyCodes = new Set([21, 18, 229]);
  const imeCodes = new Map([
    ['HangulMode','Lang1'], ['HanjaMode','Lang2'], ['Eisu','Lang2'], ['Alphanumeric','Lang2'],
    ['KanaMode','KanaMode'], ['Hiragana','KanaMode'], ['Katakana','KanaMode'],
    ['HiraganaKatakana','KanaMode'], ['Convert','Convert'], ['NonConvert','NonConvert'],
  ]);
  // Resolve missing Shift codes before routing so shortcut suspension, repeats
  // and releases use the same physical key as the original press.
  let inferredShift;
  function rawKeyCode(event) {
    const raw = event.code && event.code !== 'Unidentified' ? event.code : '';
    if (modifierBits[raw] === 1 || (!raw && event.key === 'Shift')) {
      const side = raw || (event.location === 2 ? 'ShiftRight' : event.location === 1 ? 'ShiftLeft' : '');
      if (event.type === 'keyup' || event.repeat) {
        // A location-less press can acquire a side again on release.
        if (side) return !held.has(side) && held.has(inferredShift) ? inferredShift : side;
        return [...held].reverse().find(code => modifierBits[code] === 1) || 'ShiftLeft';
      }
      if (side && side === inferredShift && held.has(side)) return side === 'ShiftLeft' ? 'ShiftRight' : 'ShiftLeft';
      return side || (held.has('ShiftLeft') ? 'ShiftRight' : 'ShiftLeft');
    }
    if (raw) return raw;
    return event.key === 'Escape' || event.key === 'Esc' ? 'Escape' : '';
  }
  function resolveKeyCode(event, raw) {
    if (event.key === 'HangulMode') return 'Lang1';
    return raw || imeCodes.get(event.key) || '';
  }
  function matchesResolvedEntry(raw, event, entry) {
    if (!entry) return false;
    if (raw) return true;
    if (imeCodes.has(event.key)) return imeCodes.get(event.key) === entry.code;
    if (!hangulDegradedKeys.has(event.key || '')) return false;
    const kc = event.keyCode || 0;
    if (kc && kc !== entry.keyCode && !hangulDegradedKeyCodes.has(kc)) return false;
    if (event.location && entry.location && event.location !== entry.location) return false;
    return true;
  }
  function hasResolvedKey(event) {
    const raw = rawKeyCode(event);
    if (resolveKeyCode(event, raw)) return true;
    if (event.type !== 'keyup' && !event.repeat) return false;
    return matchesResolvedEntry(raw, event, resolvedCodes.get(raw));
  }
  function hardwareKey(event) {
    const down = event.type === 'keydown';
    const raw = rawKeyCode(event);
    if (useDesktopKeys() && inputPaused()) {
      if (switchingView()) router.switchOnly(event, raw, down);
      return;
    }
    const entry = resolvedCodes.get(raw);
    const prev = matchesResolvedEntry(raw, event, entry) ? entry.code : undefined;
    // A Hangul key can be reported as AltRight on release. It must not
    // start the application switcher or be discarded as an orphan Alt.
    const code = (!down || event.repeat) && prev ? prev : resolveKeyCode(event, raw);
    const prefix = router.route(event, code, down);
    if (prefix === 'handled') return;
    if (!down && modifierBits[code] && useDesktopKeys() && !held.has(code)) return;
    if (!prefix) keyboard.flush();
    if (!code) return;
    if (modifierBits[code] === 1 && !event.repeat) {
      const ambiguous = (!event.code || event.code === 'Unidentified') && !event.location;
      if (down && ambiguous) inferredShift = code;
      else if (!down && ambiguous && held.has('ShiftLeft') && held.has('ShiftRight')) {
        // Releasing one unidentified side leaves the other side uncertain too.
        inferredShift = code === 'ShiftLeft' ? 'ShiftRight' : 'ShiftLeft';
      } else if (code === inferredShift) inferredShift = undefined;
    }
    if (down) {
      if (prev && prev !== code) {
        resolvedCodes.delete(raw);
        if (held.delete(prev)) {
          const prevWire = physicalToWire.get(prev) || prev;
          physicalToWire.delete(prev);
          key('up', prevWire, eventModifiers(event), false);
        }
      }
      if (code !== raw && !(event.repeat && prev)) {
        resolvedCodes.set(raw, { code, keyCode: event.keyCode || 0, location: event.location || 0 });
      }
    } else if (prev) resolvedCodes.delete(raw);
    const oneShot = down ? keyboard.beginControl(code) : keyboard.controlActive();
    const mods = eventModifiers(event) | (oneShot ? 2 : 0);
    if (down && getHost?.()?.platform === 'windows' &&
        (mods & 2) && (mods & 4) && !(mods & 8) &&
        (code === 'End' || code === 'Delete')) {
      event.preventDefault();
      if (!event.repeat) sendSas();
      return;
    }
    const isMod = Boolean(modifierBits[code]);
    if (down && isAppleClient) {
      if (!isMod && !event.repeat && metaChordKeys.size) flushMetaChordKeys(mods);
      if (!isMod && !held.has(code) && (event.metaKey || hasPhysicalMeta())) {
        metaChordKeys.add(code);
      }
    }
    const plain = code === 'KeyV' && (mods & 15) === 9 && getHost?.()?.platform === 'macos';
    const clipAction = plain ? 'paste' : isClipboardShortcut(code, mods, getHost?.()?.platform);
    if (down && clipAction === 'paste' && onBeforePaste) {
      if (event.repeat) { event.preventDefault(); return; }
      const pasteKey = () => {
        const shifts = plain ? [...wireHeld].filter(c => modifierBits[c] === 1) : [];
        for (const c of shifts) emitKey('up', c);
        emitKey('down', 'KeyV', plain ? mods & ~1 : mods, false);
        for (const c of shifts) emitKey('down', c);
      };
      const isNativePaste = isMacClient
        ? (event.metaKey && !event.ctrlKey)
        : (event.ctrlKey && !event.metaKey);
      held.add(code);
      clearPendingPaste();
      if (!isNativePaste) {
        event.preventDefault();
        paste(
          pasteKey,
          undefined,
          () => { held.delete('KeyV'); metaChordKeys.delete('KeyV'); }, { plain },
        );
        return;
      }
      let resolvePaste;
      const payloadPromise = new Promise((resolve) => { resolvePaste = resolve; });
      const entry = {
        resolve(payload) {
          if (pendingPaste === entry) pendingPaste = null;
          clearTimeout(entry.timer);
          restoreFromPasteCatcher();
          resolvePaste(payload);
        },
        // Never race a slow native file event against an async text-only read.
        timer: setTimeout(() => entry.resolve(undefined), 700),
      };
      pendingPaste = entry;
      if (pasteCatcher && document.activeElement === stage) {
        capturingPaste = true;
        pasteCatcher.focus({ preventScroll: true });
      }
      paste(
        pasteKey,
        payloadPromise,
        () => { held.delete('KeyV'); metaChordKeys.delete('KeyV'); }, { plain },
      );
      return;
    }
    if (down && !event.repeat && clipAction === 'copy' && onRemoteClipboardAction) {
      enqueue(() => onRemoteClipboardAction());
    }
    event.preventDefault();
    let wireCode;
    if (down) {
      held.add(code);
      wireCode = physicalToWire.get(code) || mapWireCode(code);
      const duplicate = isMod && keyboard.owned(wireCode);
      if (isMod) physicalToWire.set(code, wireCode);
      if (duplicate) return;
      if (prefix) {
        const physical = rawEventModifiers(event) & 15;
        keyboard.defer(wireCode, mods, prefix === 'complete' && Boolean(physical & (physical - 1)), prefix === 'altgr' ? 30 : 130);
        return;
      }
    } else {
      held.delete(code);
      wireCode = physicalToWire.get(code) || code;
      physicalToWire.delete(code);
      if (isMod && keyboard.owned(wireCode)) return;
      if (metaChordKeys.size) {
        if (isMetaCode(code)) {
          if (!hasPhysicalMeta()) flushMetaChordKeys(mods);
        } else {
          metaChordKeys.delete(code);
        }
      }
      if (latched.delete(code)) onModifiersChange?.();
    }
    key(down ? 'down' : 'up', wireCode, mods, event.repeat);
    if (!down) keyboard.endControl(code);
  }
  const connectionEl = document.getElementById?.('connection') || null;
  const panelEl = document.getElementById?.('panel') || null;
  const isUnclaimedFocus = (node) =>
    !node || node === window || node === document ||
    node === document.body || node === document.documentElement;
  function fallbackHardwareKey(event) {
    if (event.defaultPrevented || !hasResolvedKey(event)) return;
    if (!isUnclaimedFocus(document.activeElement) || !isUnclaimedFocus(event.target)) return;
    if (connectionEl && !connectionEl.hidden) return;
    if (panelEl?.open || document.getElementById?.('toolMenu')?.hidden === false) return;
    if (event.type === 'keydown') stage.focus?.({ preventScroll: true });
    hardwareKey(event);
  }
  stage.addEventListener('keydown', hardwareKey);
  stage.addEventListener('keyup', hardwareKey);
  window.addEventListener('keydown', fallbackHardwareKey);
  window.addEventListener('keyup', fallbackHardwareKey);
  window.addEventListener('paste', (event) => {
    if (!onBeforePaste || !pendingPaste) return;
    if (document.activeElement !== stage && !stage.contains(document.activeElement)) return;
    event.preventDefault();
    pendingPaste.resolve(extractClipboardData(event.clipboardData));
  });

  const {
    renderCursor,
    updateHudAvoidance,
    clearHudAvoidance,
    moveMouse,
    flushPendingTap,
    cancelGesture,
    cancelSoftKeyboard,
    isTouchGestureActive,
    openSoftKeyboard,
    closeSoftKeyboard,
    isSoftKeyboardOpen,
  } = installTouchInput({
    getHost,
    stage,
    zoom,
    touchViewer,
    touchCursor,
    softKeyboard,
    mode,
    state,
    modifiers,
    pointAt,
    pointer,
    commitTap,
    send,
    transmit,
    emitKey,
    enqueue,
    paste,
    keyTap,
    clearLatched,
    consumeLatched,
    releaseLatchedCodes,
    onBeforePaste,
    onRemoteClipboardAction,
  });
  flushPendingTapRef = flushPendingTap;

  function releaseModifiers() {
    // macOS may omit the non-modifier keyup inside a Command chord. Once
    // Meta is suspended, its physical keyup can no longer perform this fix.
    flushMetaChordKeys(0);
    keyboard.clearModifiers();
    inferredShift = undefined;
    router.reset();
    clearLatched();
    // Keep ordering with a paste in progress. Never release a drag here.
    enqueue(() => {
      for (const code of [...wireHeld]) if (modifierBits[code]) emitKey('up', code, 0);
    });
  }
  function releaseKeyboard(emitWire = true, preserveChord = false) {
    router.reset(preserveChord);
    keyboard.flush(true);
    const hadLatched = latched.size > 0;
    if (emitWire) {
      for (const code of [...wireHeld]) emitKey('up', code, 0);
    }
    keyboard.clear();
    inferredShift = undefined;
    resolvedCodes.clear();
    metaChordKeys.clear();
    latched.clear();
    pendingModReleases.clear();
    if (hadLatched) onModifiersChange?.();
  }
  function releaseAll(emitWire = true, preserveChord = false) {
    cancelPending?.();
    rawTransmit.cancelPending?.();
    cancelSoftKeyboard();
    inputGeneration++;
    for (const ctrl of activePasteControllers) {
      try { ctrl.abort('release'); } catch {}
    }
    activePasteControllers.clear();
    clearPendingPaste();
    pendingInput = null;
    queuedMove = null;
    queuedTaps.length = 0;
    endPinch();
    releaseKeyboard(emitWire, preserveChord);
    if (emitWire) {
      const buttonsToRelease = wireButtons | state.buttons;
      for (let button = 0; button < buttonBits.length; button++)
        if (buttonsToRelease & buttonBits[button]) pointer('up', button);
    }
    state.buttons = 0;
    wireButtons = 0;
    cancelGesture();
  }
  function sendSas() {
    releaseAll();
    return transmit({ type: 'sas' });
  }
  setReliableChannelCloseHandler(() => releaseAll(false));
  // Release device state on deactivation.
  window.addEventListener('blur', () => releaseAll());
  stage.addEventListener('blur', () => {
    if (capturingPaste) return;
    flushPendingTap();
    const surviving = queuedTaps.splice(0);
    releaseAll();
    for (const { tap, emitTap } of surviving) emitTap(tap, true);
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) releaseAll();
  });
  return {
    releaseAll, releaseKeyboard, releaseModifiers,
    releaseForView: () => releaseAll(true, true),
    desktopKeys, client, layout,
    saveDesktopKeys() {
      releaseKeyboard();
      return saveKeys(desktopKeys);
    },
    sendSas,
    openSoftKeyboard,
    closeSoftKeyboard,
    isSoftKeyboardOpen,
    getAnchorClientY() {
      const { frame } = zoom;
      if (!frame) return null;
      const anchorY = lastClick.button >= 0 ? lastClick.y : state.pos.y;
      return frame.top + anchorY * frame.height;
    },
    keyTap,
    armControl() {
      releaseKeyboard();
      keyboard.armControl();
    },
    commitText(text) {
      if (inputPaused() || !useDesktopKeys() || !panelEl?.open || typeof text !== 'string' || !text ||
          text.length > 256 || /[\x00-\x1f\x7f]/.test(text)) return false;
      releaseAll();
      return transmit({type:'text', text});
    },
    sendEscape(event) { router.sendEscape(event); },
    testEscape() {
      releaseAll();
      const down = emitKey('down', 'Escape');
      return down && emitKey('up', 'Escape');
    },
    keyCombo(modCode, keyCode, pasteOptions = {}) {
      const codes = Array.isArray(modCode) ? modCode : [modCode];
      const bit = codes.reduce((mask, c) => mask | (modifierBits[c] || 0), 0);
      const consumed = consumeLatched();
      const combo = () => {
        const pressed = codes.filter(code => !wireHeld.has(code));
        for (const code of pressed) emitKey('down', code, 0);
        emitKey('down', keyCode, 0);
        emitKey('up', keyCode, 0);
        for (const code of pressed.reverse()) emitKey('up', code, 0);
        if (consumed.length) releaseLatchedCodes(consumed, emitKey);
      };
      const clipboard = isClipboardShortcut(keyCode, bit, getHost?.()?.platform);
      if (onBeforePaste && clipboard === 'paste') {
        paste(combo, pasteOptions.payload, () => {
          if (consumed.length) releaseLatchedCodes(consumed, emitKey);
        }, pasteOptions);
      }
      else if (onRemoteClipboardAction && clipboard === 'copy') {
        enqueue(() => {
          onRemoteClipboardAction();
          combo();
        });
      } else enqueue(combo);
    },
    toggleModifier,
    clearLatched,
    hasModifier: (code) => latched.has(code),
    set onModifiersChange(fn) {
      onModifiersChange = fn;
    },
    showCursor() {
      if (zoom.frame) {
        moveMouse(0, 0);
        pointer('move', 0, modifiers());
      } else {
        renderCursor();
      }
    },
    syncCursor() {
      renderCursor();
    },
    flushPendingTap,
    mouseButtonDown(button) {
      if (!zoom.frame || !buttonBits[button]) return;
      moveMouse(0, 0);
      if (!(state.buttons & buttonBits[button])) pointer('down', button, modifiers());
    },
    mouseButtonUp(button) {
      if (state.buttons & buttonBits[button]) pointer('up', button, modifiers());
    },
    dragMouse(dx, dy) {
      if (!zoom.frame) return;
      moveMouse(dx, dy);
      pointer('move', 0, modifiers());
    },
    scroll(dx, dy) {
      if (!zoom.frame) return;
      send({ type: 'wheel', ...state.pos, dx, dy, modifiers: modifiers() });
    },
  };
}
