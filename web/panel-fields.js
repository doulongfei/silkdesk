export function el(tag, text, css) {
  const n = document.createElement(tag);
  if (text) n.textContent = text;
  if (css) n.className = css;
  return n;
}

export function segmentedField(parent, label, choices, selected, onChange) {
  const row = el('div', null, 'field');
  const group = el('div', null, 'segmented');
  group.setAttribute('role', 'group');
  group.setAttribute('aria-label', label);
  const buttons = [];
  for (const [value, title] of choices) {
    const button = el('button', title);
    button.type = 'button';
    button.setAttribute('aria-pressed', String(value === selected));
    button.onclick = () => {
      for (const item of buttons) item.setAttribute('aria-pressed', String(item === button));
      onChange(value);
    };
    buttons.push(button);
    group.append(button);
  }
  row.append(el('span', label), group);
  parent.append(row);
  return row;
}

export function selectField(parent, label, choices, selected, onChange) {
  const row = el('label', null, 'field');
  const select = el('select');
  for (const [value, title] of choices) select.add(new Option(title, value));
  select.value = selected;
  select.onchange = () => onChange(select.value);
  row.append(el('span', label), select);
  parent.append(row);
  return row;
}


// Mutually exclusive pages, with ordinary buttons for native keyboard access.
export function pageGroup(root, title, items, storageKey) {
  const bar = el('div', null, 'pageGroup');
  bar.setAttribute('role', 'group');
  bar.setAttribute('aria-label', title);
  const pages = {};
  let selected;
  function show(key) {
    if (selected && key !== selected) pages[selected].querySelector('#localIme')?.dispatchEvent(new Event('cleartext'));
    selected = key;
    for (const button of bar.children) {
      const active = button.dataset.page === key;
      button.setAttribute('aria-pressed', String(active));
      pages[button.dataset.page].hidden = !active;
    }
    root.closest('dialog').scrollTop = 0;
  }
  root.append(bar);
  for (const [key, label] of items) {
    const button = el('button', label);
    button.type = 'button';
    button.dataset.page = key;
    button.onclick = () => {
      show(key);
      if (storageKey) try { localStorage.setItem(storageKey, key); } catch {}
    };
    bar.append(button);
    pages[key] = el('section', null, 'panelPage');
    root.append(pages[key]);
  }
  let start;
  if (storageKey) try { start = localStorage.getItem(storageKey); } catch {}
  show(items.some(([key]) => key === start) ? start : items[0][0]);
  return pages;
}
