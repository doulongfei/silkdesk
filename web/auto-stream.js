// An envelope for the existing TailRTC controller. Never use received Mbps as
// link capacity: a still desktop can legitimately send almost nothing.
const levels = [
  { autoHeight: 720, fps: 30, maxBitrateMbps: 4 },
  { autoHeight: 1080, fps: 30, maxBitrateMbps: 8 },
  { autoHeight: 1080, fps: 60, maxBitrateMbps: 15 },
  { autoHeight: 1440, fps: 60, maxBitrateMbps: 30 },
  { autoHeight: 2160, fps: 60, maxBitrateMbps: 45 },
];

export function autoStream(host, prefs, plan) {
  if (host?.adaptiveStream !== 1 || host.platform !== 'macos' || !host.directLock ||
      prefs.dataSaver || prefs.lan) return null;
  const { pixelWidth: w, pixelHeight: h } = plan.geometry;
  const needed = Math.max(Math.min(w, h), Math.max(w, h) * 9 / 16);
  const top = levels.findIndex((l, i) => i >= 2 && l.autoHeight >= needed);
  const ladder = levels.slice(0, top < 0 ? levels.length : top + 1);
  if (needed <= 720) ladder.splice(1, 1);
  const standard = ladder.findIndex(l => l.fps === 60);
  let index = Math.min(ladder.length - 1, standard + (host.vpnPath ? 0 : 1));
  // Reserve high refresh for a sustained healthy link and capable endpoints.
  if (plan.fps > 60) ladder.push({ ...ladder.at(-1), fps: plan.fps });
  let previousTime, path, bad = 0, severe = 0, good = 0, warm = 5;
  let cooldown = 0, trialUntil = 0, noUpgrade = 0;
  let busy = false, reason = '', stopped = false;

  function clear() { good = bad = severe = 0; }
  async function sample(stats, pair, time, apply) {
    if (busy || stopped || !Number.isFinite(time)) return;
    if (previousTime != null && (time - previousTime > 2500 || time <= previousTime || pair?.id !== path)) {
      clear();
      warm = 5;
    }
    previousTime = time;
    path = pair?.id;
    if (warm > 0) { warm--; return; }
    const current = ladder[index];
    const { capture, receive, display, jitterMs, bufferMs, target, loss, dropped, received } = stats;
    // Require real motion or enough inbound frames when host samples are missing.
    if (stats.idle || (capture ?? receive ?? 0) < 8 || !(received > 0)) return clear();
    const rtt = pair?.currentRoundTripTime * 1000;
    const slow = display != null && display < Math.min(current.fps, capture ?? receive) * 0.6;
    const drops = dropped >= 3 || stats.sendDrops >= 3 || stats.encoderDrops >= 3;
    const queue = stats.sendMs > 60 || stats.waitMs > 35 || stats.decMs > 1000 / current.fps;
    const jitter = jitterMs > 30, delay = bufferMs > 80;
    const low = target > 0 && target < current.maxBitrateMbps * 0.35;
    // A starving receiver may have no buffer sample at all. Only trust sparse
    // data if the host is moving, frames are missing and another signal agrees.
    const starving = capture >= 15 && receive != null && receive < Math.min(current.fps, capture) / 3 &&
      (low || drops || queue);
    const complete = received >= 20 && [jitterMs, bufferMs, loss].every(Number.isFinite);
    if (!complete && !starving) return clear();
    const stress = [jitter, delay, loss > 2, drops, slow, queue, low].filter(Boolean).length;
    const critical = starving || (loss > 5 || bufferMs > 160 || dropped >= 8) && stress >= 2;
    const congested = starving || stress >= 2 || (loss > 5 && received >= 100);
    const healthy = complete && !starving && !stress && loss < 0.5 && jitterMs < 10 && bufferMs < 40 &&
      Number.isFinite(rtt) && target >= current.maxBitrateMbps * (rtt < 150 ? 0.75 : 0.9) &&
      display != null && display >= Math.min(current.fps, capture ?? receive) * 0.85;
    bad = congested ? bad + 1 : 0;
    severe = critical ? severe + 1 : 0;
    good = healthy ? good + 1 : 0;

    const down = index > 0 && (severe >= 2 || (bad >= 3 && time >= cooldown));
    const up = index + 1 < ladder.length && good >= 20 && time >= noUpgrade && time >= cooldown;
    if (!down && !up) return;
    const next = index + (down ? -1 : 1);
    if (up && ladder[next].fps > 60 && !(stats.autoFpsLimit >= ladder[next].fps)) return;
    const rollback = down && time <= trialUntil;
    const cause = up ? 'stable' : rollback ? 'rollback' : jitter || delay ? 'buffer'
      : loss > 2 || low ? 'network' : 'frames';
    busy = true;
    clear();
    try {
      // Only commit a transition confirmed by this view's host.
      await apply(ladder[next]);
      index = next;
      reason = cause;
      if (rollback) noUpgrade = time + 30000;
      trialUntil = up ? time + 10000 : 0;
      cooldown = time + (up ? 0 : 5000);
    } catch {
      // A lost response may have been applied. Do not replay it or reconnect.
      stopped = true;
      reason = 'paused';
    } finally { busy = false; }
  }
  return { get current() { return ladder[index]; }, get reason() { return reason; }, sample };
}
