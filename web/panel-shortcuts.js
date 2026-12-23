import { el } from './panel-stream.js';
import { bindingRisk, actions, availableAction, systemActions, binding, chord, composing, defaultBinding, label, protectedAlt, validBinding } from './keyboard-shortcuts.js';
import { mappedKey } from './keyboard-mapping.js';
import { editBinding } from './keyboard-settings.js';
import { t } from './i18n.js';

export function actionName(id) {
  return id.startsWith('screen') ? t('toolbar.display') + ' ' + id.slice(6) : t('keys.action.' + id);
}

export function renderBindings({ group, keys, save, button, getSwap, getHost, mac, enableCycle }) {
  const hint = t(mac ? 'keys.macRecordHint' : 'keys.recordHint');
  const primaryMessage = el('p', hint, 'sub keyMessage');
  primaryMessage.setAttribute('role', 'status');
  const systemMessage = el('p', hint, 'sub keyMessage');
  systemMessage.setAttribute('role', 'status');
  const list = el('div', null, 'keyRows');
  const system = el('details');
  const alternatives = el('div', null, 'keyRows');
  system.append(el('summary', t('keys.alternatives')), el('p', t('keys.reserved'), 'sub'), systemMessage, alternatives);
  const defaults = button(t('keys.restoreAll'), () => {
    keys.prefix = 'Ctrl+Alt';
    delete keys.bindings;
    save();
    primaryMessage.textContent = systemMessage.textContent = hint;
    refresh();
  });
  group.append(primaryMessage, list, defaults);
  group.after(system);
  group.addEventListener('displaychange', refresh);
  function refresh() {
    list.replaceChildren();
    alternatives.replaceChildren();
    const count = getHost()?.displays?.length ?? 0;
    for (const id of actions) {
      if (!availableAction(id, count, mac)) continue;
      const alternate = systemActions.includes(id);
      const message = alternate ? systemMessage : primaryMessage;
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
          if (error.startsWith('screen') && !availableAction(error, count, mac))
            message.textContent += ' · ' + t('keys.hiddenDisplay');
          enabled.checked = b.enabled;
          if (mode) mode.value = modeValue;
          message.scrollIntoView({block:'nearest'});
          return;
        }
        save();
        const saved = binding(keys, id);
        const risk = saved.enabled && bindingRisk(saved.chord, mac, keys);
        message.textContent = risk ? t('keys.' + risk) : hint;
        refresh();
      };
      enabled.onchange = () => apply({enabled:enabled.checked});
      const name = el('label');
      const modeValue = !b.enabled ? 'off' : b.auto ? 'auto' : 'always';
      const mode = id === 'escape' ? el('select') : null;
      if (mode) {
        for (const value of ['always','auto','off'])
          mode.add(new Option(t(value === 'off' ? 'panel.off' : 'keys.esc.' + value), value));
        mode.id = 'escapeMode';
        mode.value = modeValue;
        mode.onchange = () => apply({ enabled:mode.value !== 'off', auto:mode.value === 'auto' });
        name.append(el('span', title), mode);
      } else name.append(enabled, el('span', title));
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
          const risk = bindingRisk(value, mac, keys);
          message.textContent = t(risk ? 'keys.' + risk : 'keys.invalid');
          record.textContent = t('keys.invalid');
          return;
        }
        stop();
        apply({chord:value, enabled:true, auto:b.enabled && b.auto});
      };
      const reset = button('↺', () => apply(defaultBinding(id, 'Ctrl+Alt', false, mac)));
      reset.title = t('keys.reset') + ' · ' + title;
      reset.setAttribute('aria-label', reset.title);
      row.append(name, record, reset);
      if (id === 'previousApp') {
        row.append(el('small', t('keys.trigger') + ' ' + label(b.chord,mac) + ' → ' + t('keys.targetApp'), 'keyMessage'));
      }
      if (mode) row.append(el('small', t('keys.esc.hint')));
      if (b.enabled) {
        const risk = bindingRisk(b.chord, mac, keys);
        if (risk) row.append(el('small', t('keys.' + risk), 'keyMessage'));
        if (/^Alt\+(Shift\+)?Tab$/.test(b.chord) && risk !== 'cycleRisk')
          row.append(el('small', t('keys.cycleRisk'), 'keyMessage'));
        if (id === 'previousApp' && /^Alt\+(Shift\+)?Tab$/.test(b.chord)) {
          const migrate = button(t('keys.migrateCycle'), () => {
            enableCycle();
            apply({enabled:false});
          });
          migrate.id = 'migrateCycle';
          row.append(migrate);
        }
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

        const common = right.some(combo => /^⌘ (?:[ACFHLNQRSTVWXZ]|Tab|Space)$|^⌘⇧ [TZ]$|^⌃ [CDZ]$/.test(combo));
        const warning = el('small',
          t('keys.shadows') + ' ' + [...new Set(right)].join(' / ') +
          (common ? ' · ' + t('keys.common') : ''));
        if (common) warning.className = 'keyMessage';
        row.append(warning);
      }
      if (mac && id === 'spotlight' && b.chord === 'Ctrl+Alt+Space')
        row.append(el('small', t('keys.spaceConflict'), 'keyMessage'));
      (alternate ? alternatives : list).append(row);
    }
  }
  refresh();
  return refresh;
}
