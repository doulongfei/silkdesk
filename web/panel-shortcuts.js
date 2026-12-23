import { el } from './panel-stream.js';
import { actions, binding, chord, composing, defaultBinding, label, protectedAlt, validBinding } from './keyboard-shortcuts.js';
import { mappedKey } from './keyboard-mapping.js';
import { editBinding } from './keyboard-settings.js';
import { t } from './i18n.js';

export function actionName(id) {
  return id.startsWith('screen') ? t('toolbar.display') + ' ' + id.slice(6) : t('keys.action.' + id);
}

export function renderBindings({ group, keys, save, button, getSwap, getHost, mac }) {
  const hint = t(mac ? 'keys.macRecordHint' : 'keys.recordHint');
  const message = el('p', hint, 'sub keyMessage');
  message.setAttribute('role', 'status');
  const list = el('div', null, 'keyRows');
  const defaults = button(t('keys.restoreAll'), () => {
    keys.prefix = 'Ctrl+Alt';
    delete keys.bindings;
    save();
    message.textContent = hint;
    refresh();
  });
  group.append(message, list, defaults);
  function refresh() {
    list.replaceChildren();
    for (const id of actions) {
      const b = binding(keys, id);
      const row = el('div', null, 'keyRow');
      const title = actionName(id);
      const enabled = el('input');
      enabled.type = 'checkbox';
      enabled.checked = b.enabled;
      enabled.setAttribute('aria-label', title);
      enabled.dataset.enableAction = id;
      const apply = change => {
        const error = editBinding(keys, id, change);
        if (error) {
          message.textContent = error === 'invalid' ? t('keys.invalid') : t('keys.duplicate') + ' ' + actionName(error);
          enabled.checked = b.enabled;
          message.scrollIntoView({block:'nearest'});
          return;
        }
        save();
        message.textContent = hint;
        refresh();
      };
      enabled.onchange = () => apply({enabled:enabled.checked});
      const name = el('label');
      name.append(enabled, el('span', title + (b.auto ? ' · ' + t('keys.fallback') : '')));
      const record = button(label(b.chord, mac), () => {
        record.focus();
        record.dataset.recording = 'true';
        record.textContent = t('keys.recording');
        message.textContent = hint;
      });
      record.dataset.record = id;
      record.title = t('keys.record') + ' · ' + title;
      const stop = () => {
        delete record.dataset.recording;
        record.textContent = label(b.chord, mac);
      };
      const held = new Set();
      record.onblur = () => { held.clear(); stop(); };
      record.onkeyup = event => held.delete(event.code);
      record.onkeydown = e => {
        if (!record.dataset.recording) return;
        e.stopPropagation();
        if (composing(e)) return;
        e.preventDefault();
        if (e.code === 'Escape') return stop();
        if (e.repeat) return;
        held.add(e.code);
        if (/^(Alt|Shift|Meta|Control)(Left|Right)$/.test(e.code)) return;
        const value = chord(e);
        if (!validBinding(value) || protectedAlt(e, held, keys, mac)) {
          message.textContent = t('keys.invalid');
          record.textContent = t('keys.invalid');
          return;
        }
        stop();
        apply({chord:value, enabled:true, auto:b.auto && value === b.chord});
      };
      const reset = button('↺', () => apply(defaultBinding(id)));
      reset.title = t('keys.reset') + ' · ' + title;
      reset.setAttribute('aria-label', reset.title);
      row.append(name, record, reset);
      if (id === 'previousApp') {
        row.append(el('small', t('keys.trigger') + ' ' + label(b.chord,mac) + ' → ' + t('keys.targetApp'), 'keyMessage'));
      }
      if (b.enabled) {
        const right = ['Left','Right'].map(side => {
          const parts = label(b.chord).split('+');
          const last = parts.pop();
          return parts.map(m => {
            if (m === 'Shift') return '⇧';
            const code = ({Ctrl:'Control', Win:'Meta', Alt:'Alt'})[m] + side;
            const target = mappedKey(code, keys.map, getSwap()).replace(/Left|Right/, '');
            return {Control:'⌃', Meta:'⌘', Alt:'⌥'}[target];
          }).join('') + ' ' + last;
        });
        const inactive = id.startsWith('screen') && ((getHost()?.displays?.length || 0) < Math.max(2, Number(id.slice(6))));
        const common = right.some(combo => /^⌘ (?:[ACFHLNQRSTVWXZ]|Tab|Space)$|^⌘⇧ [TZ]$|^⌃ [CDZ]$/.test(combo));
        const warning = el('small', inactive ? t('keys.noDisplay') :
          t('keys.shadows') + ' ' + [...new Set(right)].join(' / ') +
          (common ? ' · ' + t('keys.common') : ''));
        if (common && !inactive) warning.className = 'keyMessage';
        row.append(warning);
      }
      list.append(row);
    }
  }
  refresh();
  return refresh;
}
