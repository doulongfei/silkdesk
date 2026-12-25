import { api } from './api.js';
import { t } from './i18n.js';
import { el } from './panel-fields.js';

export function renderWakePanel({content, getHost, showToast}) {
  const wakeablePeers = getHost()?.wakeablePeers;
  if (Array.isArray(wakeablePeers) && wakeablePeers.length > 0) {
    const wolSection = el('div', null, 'wolSection');
    wolSection.append(el('div', t('wol.section'), 'wolTitle'));
    const wolList = el('div', null, 'wolList');
    const formatLastSeen = (raw) => {
      if (!raw || typeof raw !== 'string') return '';
      const ts = Date.parse(raw);
      if (!Number.isFinite(ts) || new Date(ts).getUTCFullYear() < 2000) return '';
      const elapsed = Math.max(0, Math.floor((Date.now() - ts) / 1000));
      if (elapsed < 60) return t('time.justNow');
      if (elapsed < 3600) return t('time.minAgo', { n: Math.floor(elapsed / 60) });
      if (elapsed < 86400) return t('time.hourAgo', { n: Math.floor(elapsed / 3600) });
      return t('time.dayAgo', { n: Math.floor(elapsed / 86400) });
    };
    for (const peer of wakeablePeers) {
      if (!peer?.mac) continue;
      const row = el('div', null, 'wolRow');
      const info = el('div', null, 'wolInfo');
      const rel = formatLastSeen(peer.lastSeen);
      const meta = rel ? `${t('wol.offline')} · ${rel}` : t('wol.offline');
      info.append(el('span', peer.name || peer.mac, 'wolName'), el('span', meta, 'wolMeta'));
      const btn = el('button', t('wol.wake'), 'wolBtn');
      btn.type = 'button';
      btn.onclick = async () => {
        btn.disabled = true;
        try {
          const payload = { mac: peer.mac };
          if (peer.broadcast) payload.broadcast = peer.broadcast;
          const res = await api('/api/wake', 'POST', payload);
          const via = res?.via || getHost()?.name || '';
          if (showToast) showToast(t('wol.sentVia', { host: via }), 4000);
        } catch (error) {
          if (showToast) showToast(error?.message || t('wol.failed'), 5000);
        } finally {
          btn.disabled = false;
        }
      };
      row.append(info, btn);
      wolList.append(row);
    }
    if (wolList.childElementCount > 0) {
      wolSection.append(wolList);
      content.append(wolSection);
    }
  }

}
