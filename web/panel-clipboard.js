import { el, pageGroup, selectField } from './panel-fields.js';
import { t } from './i18n.js';

export function renderClipboardPanel({content, clipboard, input, closePanel}) {
    const prefs = clipboard.preferences();
    const pages = pageGroup(content, t('clip.title'), [['paste', t('ui.clip')], ['files', t('ui.files')], ['sync', t('ui.sync')]]);
    const fields = el('div', null, 'clipFields');
    const actions = el('div', null, 'clipActions');
    const uploads = el('div', null, 'clipActions');
    const checks = [];
    const action = (name, fn) => {
      const btn = el('button', t('clip.' + name));
      btn.type = 'button';
      btn.onclick = () => { closePanel(); fn(); };
      (name.startsWith('pick') ? uploads : actions).append(btn);
      return btn;
    };
    const send = action('send', () => clipboard.send());
    const pull = action('pull', () => clipboard.pull());
    const files = action('pickFiles', () => clipboard.chooseFiles());
    const folder = action('pickFolder', () => clipboard.chooseFiles(true));
    folder.hidden = !('webkitdirectory' in document.createElement('input'));
    const paste = action('paste', () => input.keyCombo('MetaLeft', 'KeyV', { force: true }));
    const plain = action('plain', () => input.keyCombo('MetaLeft', 'KeyV', { force: true, plain: true }));
    function refresh() {
      const p = clipboard.preferences();
      const inactive = !p.text && !p.image && !p.files && !p.html;
      send.disabled = paste.disabled = inactive || p.mode === 'off' || p.mode === 'receive';
      pull.disabled = inactive || !clipboard.receiving();
      plain.disabled = send.disabled || !p.text;
      files.disabled = folder.disabled = send.disabled || !p.files;
      for (const field of checks) field.disabled = p.mode === 'off';
    }

    const directions = [['both','both'], ['send','sendOnly'], ['receive','receiveOnly'], ['off','off']];
    const modeRow = selectField(pages.sync, t('clip.mode'), directions.map(([value, id]) =>
      [value, t('clip.' + id)]), prefs.mode, mode => {
      clipboard.configure({ mode });
      refresh();
    });
    for (const type of ['text', 'html', 'image', 'files']) {
      const field = el('input');
      field.type = 'checkbox';
      field.name = type;
      field.checked = prefs[type];
      field.onchange = () => { clipboard.configure({ [type]: field.checked }); refresh(); };
      const row = el('label');
      row.append(field, el('span', t('clip.' + type)));
      checks.push(field);
      fields.append(row);
    }
    clipboard.onPreferences = next => {
      modeRow.querySelector('select').value = next.mode;
      for (const field of checks) field.checked = next[field.name];
      refresh();
    };
    pages.sync.append(fields);
    pages.paste.append(actions, el('p', t('clip.detail'), 'clipDetail'));
    const queue = document.getElementById('transferQueue');
    const tasks = el('button', t('ui.tasks'), 'panelActionBtn');
    tasks.type = 'button';
    tasks.onclick = () => {
      closePanel();
      queue.dispatchEvent(new Event('showtasks'));
    };
    const update = () => {
      tasks.disabled = queue.hidden;
      tasks.textContent = queue.hidden ? t('ui.emptyTasks') : t('ui.tasks');
    };
    const observer = new MutationObserver(update);
    observer.observe(queue, {attributes:true, attributeFilter:['hidden']});
    update();
    pages.files.append(uploads, tasks, el('p', t('ui.resume'), 'clipDetail'));
    refresh();
    return () => {
      clipboard.onPreferences = null;
      observer.disconnect();
    };
}
