// A switch needs both control-plane success and evidence from the compositor.
// RTP is a wrapping 90 kHz clock. Bound the window to the longest switch.
export function displayed(stamp, first) {
  return Number.isInteger(stamp) && stamp >= 0 && stamp <= 0xffffffff &&
    Number.isInteger(first) && first >= 0 && first <= 0xffffffff &&
    ((stamp - first) >>> 0) <= 6 * 90000;
}

export function compatible(active, host, display, prefs, size) {
  const initial = active?.offerView;
  return !!initial && host?.fastDisplay === 1 && host.platform === 'macos' &&
    active.hasFrameStamp && active.viewReady && active.id && !active.waitingForScreen &&
    active.pc.connectionState === 'connected' && !display.isVirtual && !initial.virtual &&
    !(prefs.fps > initial.fps) && initial.codec === prefs.codec && initial.hdr === !!(prefs.hdr && display.hdr) &&
    !active.changingAudio && active.audio === prefs.audio && initial.lan === !!prefs.lan &&
    active.offerMaxSize?.maxWidth === size?.maxWidth && active.offerMaxSize?.maxHeight === size?.maxHeight;
}

export function beginFastDisplay({ sequence, vpn, send, notice, complete, fallback, onProof,
                                   schedule = setTimeout, clear = clearTimeout }) {
  let committed = false, stopped = false, proof, last, awaitingOpen = false;
  const timers = [];
  const after = (ms, task) => timers.push(schedule(() => { if (!stopped) task(); }, ms));
  function cancel() {
    if (stopped) return;
    stopped = true;
    timers.forEach(clear);
    notice(null);
  }
  function retry() {
    if (stopped) return;
    cancel();
    fallback();
  }
  function transmit(text) {
    try { if (send(text)) return; } catch {}
    retry();
  }
  function check() {
    if (stopped || awaitingOpen || !committed || !displayed(last, proof)) return;
    awaitingOpen = true;
    onProof?.();
    transmit('view-ready:' + sequence + ':' + proof);
  }
  after(vpn ? 500 : 300, () => notice('switching'));
  after(vpn ? 1500 : 1000, () => transmit('request-keyframe'));
  after(2500, () => notice('slow'));
  after(vpn ? 6000 : 4000, retry);
  return {
    cancel, retry,
    commit() { committed = true; check(); },
    frame(stamp) { last = stamp; check(); },
    message(text) {
      if (stopped) return;
      if (awaitingOpen && text === 'view-open:' + sequence) {
        cancel();
        complete();
        return;
      }
      const match = /^view-frame:([1-9]\d{0,9}):(\d{1,10})$/.exec(text);
      if (!match || Number(match[1]) !== sequence || proof !== undefined || Number(match[2]) > 0xffffffff) return;
      proof = Number(match[2]);
      check();
    },
  };
}
