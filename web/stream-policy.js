import { resolveOfferMaxSize } from './display-mode.js';

export const rates = [30, 60, 90, 120];
export const sizes = ['auto', '1080', '1440', '2160', 'native'];
export const caps = [0, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 65];

export function restoreProfile(saved, enabled) {
  const legacySaver = saved.dataSaver === undefined
    ? ['1', '6'].includes(String(saved.maxBitrate)) || (typeof saved.fps === 'number' && saved.fps <= 30)
    : !!saved.dataSaver;
  return {
    dataSaver: legacySaver,
    lan: enabled && !legacySaver && saved.lan === true,
    lanFps: [0, ...rates].includes(saved.lanFps) ? saved.lanFps : 60,
    lanSize: sizes.includes(saved.lanSize) ? saved.lanSize : 'auto',
    lanCap: caps.includes(saved.lanCap) ? saved.lanCap : 0,
    hud: saved.hud === 'detail' ? 'detail' : saved.hud === true,
  };
}

export function streamSize(touch, display, prefs) {
  if (!prefs.lan || prefs.lanSize === 'auto') return resolveOfferMaxSize(touch, display, !!prefs.dataSaver);
  if (prefs.lanSize === 'native') return null;
  const short = Number(prefs.lanSize), long = short * 16 / 9;
  return display.pixelHeight > display.pixelWidth
    ? { maxWidth: short, maxHeight: long } : { maxWidth: long, maxHeight: short };
}

export function fitGeometry(d, size) {
  const w = Number(d.pixelWidth || d.width), h = Number(d.pixelHeight || d.height);
  const scale = size ? Math.min(1, size.maxWidth / w, size.maxHeight / h) : 1;
  const even = n => Math.max(2, Math.floor(n * scale / 2) * 2);
  return { pixelWidth: even(w), pixelHeight: even(h) };
}

export function videoCap(p, geometry, mac = false) {
  if (p.dataSaver) return 3;
  if (!p.lan && !mac) return null;
  if (p.lan && p.lanCap) return p.lanCap;
  const pixels = geometry.pixelWidth * geometry.pixelHeight;
  const tier = pixels > 2560 * 1440 ? 2 : pixels > 1920 * 1080 ? 1 : 0;
  return p.lan ? [35, 50, 65][Math.min(2, tier + (p.fps > 60 ? 1 : 0))] : [25, 35, 45][tier];
}

export function planStream(p, display, viewerHz, touch, mac = false) {
  const rawHz = Number(display.refreshRate) || 60;
  const hostHz = rawHz >= 110 ? 120 : rawHz >= 82 ? 90 : 60;
  const cap = Math.min(hostHz, viewerHz || 60, p.lan && p.lanFps ? p.lanFps : 120);
  const fps = p.dataSaver ? 30 : rates.filter(x => x <= cap).pop() || 30;
  const size = streamSize(touch, display, p);
  const geometry = fitGeometry(display, size);
  return { fps, size, geometry, maxBitrateMbps: videoCap({ ...p, fps }, geometry, mac) };
}
