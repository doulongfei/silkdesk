// Use the clock local to each set of counters. Never subtract host time from browser time.
function delta(current, previous, key) {
  const a = current?.[key], b = previous?.[key];
  return Number.isFinite(a) && Number.isFinite(b) && a >= b ? a - b : null;
}
function ratio(value, count, multiplier = 1) {
  return value != null && count > 0 ? value * multiplier / count : null;
}
export function selectedVideoPair(report, video) {
  const selected = report.get(report.get(video?.transportId)?.selectedCandidatePairId);
  if (selected) return selected;
  let nominated;
  for (const pair of report.values()) {
    if (pair.type !== 'candidate-pair') continue;
    if (pair.selected) return pair;
    if (pair.nominated && pair.state === 'succeeded') nominated = pair;
  }
  return nominated;
}

export function measure(now, prior) {
  const { video, host, presented } = now;
  const ms = delta(video, prior?.video, 'timestamp');
  const hostMs = delta(host, prior?.host, 'sampleTimeMs');
  const rx = key => delta(video, prior?.video, key);
  const tx = key => delta(host, prior?.host, key);
  const capture = ratio(tx('framesCaptured'), hostMs, 1000);
  const lost = rx('packetsLost'), received = rx('packetsReceived');
  return {
    loss: received == null ? null : ratio(lost, received + lost, 100),
    capture, idle: capture === 0 && tx('idleSamples') > 0,
    encode: ratio(tx('framesEncoded'), hostMs, 1000),
    sent: ratio(tx('framesSent'), hostMs, 1000),
    receive: ratio(rx('framesReceived'), ms, 1000),
    decode: ratio(rx('framesDecoded'), ms, 1000),
    display: presented == null ? null : ratio(delta(now, prior, 'presented'), ms, 1000),
    encMs: ratio(tx('totalEncodeTime'), tx('framesEncoded'), 1000),
    decMs: ratio(rx('totalDecodeTime'), rx('framesDecoded'), 1000),
    bufferMs: ratio(rx('jitterBufferDelay'), rx('jitterBufferEmittedCount'), 1000),
    received,
    jitterMs: ratio(video.jitter, 1, 1000),
    minBufferMs: ratio(rx('jitterBufferMinimumDelay'), rx('jitterBufferEmittedCount'), 1000),
    targetBufferMs: ratio(rx('jitterBufferTargetDelay'), rx('jitterBufferEmittedCount'), 1000),
    waitMs: ratio(tx('captureWaitMs'), tx('timedCaptures')),
    sendMs: ratio(tx('sendDelayMs'), tx('framesSent')),
    coalesced: tx('coalescedFrames'), encoderDrops: tx('encoderDrops'), sendDrops: tx('sendDrops'),
    nack: rx('nackCount'), rtx: rx('retransmittedPacketsReceived'), pli: rx('pliCount'),
    dropped: rx('framesDropped'),
    mbps: ratio(rx('bytesReceived'), ms, 0.008),
    target: ratio(host?.targetBitrate, 1e6),
    limit: ratio(host?.bitrateCap, 1e6),
    fps: host?.requestedFps,
    autoFpsLimit: host?.autoFpsLimit,
  };
}

// At most 61 samples per active viewer. Clear the whole baseline on a display
// change, background suspension, track replacement or counter reset.
export function createPerformanceWindow() {
  let history = [];
  return (session, video, host, presented) => {
    const now = { session, video, host, presented, view: session?.viewSequence };
    let last = history.at(-1);
    if (last && (last.session !== session || last.view !== now.view || last.video.id !== video.id ||
        video.timestamp - last.video.timestamp > 2500 || video.timestamp <= last.video.timestamp ||
        video.framesDecoded < last.video.framesDecoded || presented < last.presented)) {
      history = [];
      last = null;
    }
    history.push(now);
    history = history.filter(s => video.timestamp - s.video.timestamp <= 60500).slice(-65);
    function windowStats(seconds) {
      const first = history.find(s => video.timestamp - s.video.timestamp <= seconds * 1000 + 500);
      const span = video.timestamp - first.video.timestamp;
      return span >= seconds * 1000 - 1500 ? measure(now, first) : null;
    }
    const current = measure(now, last);
    return { ...current, ten: windowStats(10), minute: windowStats(60) };
  };
}

export function number(value, digits = 0) {
  return Number.isFinite(value) ? value.toFixed(digits) : '—';
}

export function flow(s) {
  return [s.capture, s.encode, s.sent, s.receive, s.decode, s.display].map(v => number(v)).join(' / ');
}
