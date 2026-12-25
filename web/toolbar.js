// Store a fraction along the edge, independent of remote display resolution.
const edges = ['top', 'right', 'bottom', 'left'];
const vertical = edge => edge === 'left' || edge === 'right';
const clamp = (n, lo, hi) => Math.max(lo, Math.min(n, hi));

export function placement(edge, pos) {
  return edges.includes(edge) && Number.isFinite(pos)
    ? { edge, pos: clamp(pos, 0, 1) } : { edge: 'top', pos: .5 };
}

export function nearest(x, y, w, h) {
  const distances = [y, w - x, h - y, x];
  const edge = edges[distances.indexOf(Math.min(...distances))];
  return placement(edge, vertical(edge) ? y / h : x / w);
}

export function installToolbar({ toolbar, panel, stage, storage, t, toggle, closePanel, scheduleHide, hold }) {
  const byId = id => document.getElementById(id);
  const handle = byId('revealBar'), menu = byId('toolMenu'), more = byId('moreTools');
  const theme = byId('toolbarTheme'), preview = byId('dockPreview'), tip = byId('toolTip');
  const viewer = byId('viewer');
  const system = matchMedia('(prefers-color-scheme: light)');
  let position = placement(), drag, timer, fade;
  try {
    const saved = JSON.parse(storage.getItem('silkdesk.toolbar'));
    position = placement(saved.edge, saved.pos);
  } catch {}
  const quickKeys = byId('quickKeys');
  quickKeys.checked = storage.getItem('silkdesk.quickKeys') !== 'off';
  function syncQuickKeys() {
    byId('quickKeysOption').hidden = byId('remoteApp').hidden;
    for (const id of ['remoteEsc','remoteApp']) byId(id).style.display = quickKeys.checked ? '' : 'none';
    const quick = byId('wakeTools').parentElement;
    const empty = !Array.from(quick.querySelectorAll('button')).some(b => !b.hidden && b.style.display !== 'none');
    if (quick.hidden !== empty) quick.hidden = empty;
  }
  quickKeys.onchange = () => {
    storage.setItem('silkdesk.quickKeys',quickKeys.checked ? 'on' : 'off');
    syncQuickKeys();
    layout();
  };
  theme.value = storage.getItem('silkdesk.appearance') || 'system';
  if (!theme.value) theme.value = 'system';
  function appearance() {
    viewer.dataset.theme = theme.value === 'system' ? (system.matches ? 'light' : 'dark') : theme.value;
  }
  theme.onchange = () => { storage.setItem('silkdesk.appearance', theme.value); appearance(); };
  system.addEventListener('change', appearance);
  appearance();

  function place(node, x, y) {
    node.style.left = Math.round(x) + 'px';
    node.style.top = Math.round(y) + 'px';
  }
  function layout() {
    const { edge, pos } = position;
    const side = vertical(edge), w = viewer.clientWidth, h = viewer.clientHeight;
    const safe = getComputedStyle(viewer);
    const inset = side => parseFloat(safe.getPropertyValue('--safe-' + side)) || 0;
    const l = inset('left'), r = w - inset('right'), top = inset('top'), b = h - inset('bottom');
    const x = l + pos * (r-l), y = top + pos * (b-top);
    viewer.dataset.edge = edge;
    if (toolbar.dataset.edge !== edge) toolbar.dataset.edge = edge;
    const count = Array.from(toolbar.querySelectorAll('button')).filter(b => b.offsetWidth > 0).length;
    const room = (side ? b-top : r-l) - 30;
    const tight = count * 40 + 32 > room;
    toolbar.classList.toggle('tight',tight);
    toolbar.style.setProperty('--tool-size', (tight ? clamp(Math.floor(room / Math.max(count,1)),26,38) : 38) + 'px');
    place(handle, side ? edge === 'left' ? l : r-handle.offsetWidth : clamp(x-handle.offsetWidth/2,l,r-handle.offsetWidth),
      side ? clamp(y-handle.offsetHeight/2,top,b-handle.offsetHeight) : edge === 'top' ? top : b-handle.offsetHeight);
    const tw = toolbar.offsetWidth, th = toolbar.offsetHeight;
    const left = side ? edge === 'left' ? l+handle.offsetWidth+6 : r-tw-handle.offsetWidth-6 : clamp(x-tw/2,l+6,r-tw-6);
    const dy = Math.max(36, handle.offsetHeight+6);
    const upper = side ? clamp(y-th/2,top+6,b-th-6) : edge === 'top' ? top+dy : b-th-dy;
    place(toolbar, left, upper);
    for (const box of [menu, panel]) {
      if (box.hidden || !box.offsetWidth) continue;
      const anchor = (box === menu || menu.querySelector('[aria-expanded=true]') ? more :
        toolbar.querySelector('[aria-expanded=true]')) || toolbar;
      const rect = anchor.getBoundingClientRect();
      box.style.maxHeight = Math.max(80,b-top-16-(side ? 0 : dy+th))+'px';
      box.style.maxWidth = Math.max(120,r-l-16-(side ? tw+handle.offsetWidth+6 : 0))+'px';
      const bw = box.offsetWidth, bh = box.offsetHeight;
      place(box, side ? edge === 'left' ? left+tw+7 : left-bw-7 : clamp(rect.left+(rect.width-bw)/2,l+7,r-bw-7),
        side ? clamp(rect.top+(rect.height-bh)/2,top+7,b-bh-7) : edge === 'top' ? upper+th+7 : upper-bh-7);
    }
  }
  function save(next) {
    position = next;
    storage.setItem('silkdesk.toolbar', JSON.stringify(position));
    for (const b of menu.querySelectorAll('[data-edge]')) b.setAttribute('aria-pressed', String(b.dataset.edge === position.edge));
    layout();
  }
  function hideTip() { clearTimeout(timer); tip.hidden = true; }
  function closeMenu() {
    if (menu.hidden) return;
    menu.hidden = true;
    more.setAttribute('aria-expanded', 'false');
    scheduleHide();
  }
  function toggleMenu() {
    if (!menu.hidden) {
      closeMenu();
      if (byId('connection').hidden) stage.focus({preventScroll:true});
      return;
    }
    closePanel();
    hold();
    more.setAttribute('aria-expanded','true');
    menu.hidden = false;
    syncQuickKeys();
    Array.from(menu.querySelectorAll('button:not([hidden])')).find(b => b.offsetWidth && !b.disabled)?.focus({preventScroll:true});
    layout();
  }
  new MutationObserver(syncQuickKeys).observe(byId('wakeTools').parentElement, {
    subtree:true, attributes:true, attributeFilter:['hidden']
  });
  more.onclick = toggleMenu;
  toolbar.addEventListener('wheel', e => {
    if (vertical(position.edge) || toolbar.scrollWidth <= toolbar.clientWidth || !e.deltaY) return;
    e.preventDefault();
    toolbar.scrollLeft += e.deltaY;
  }, {passive:false});
  toolbar.addEventListener('click', e => {
    if (!more.contains(e.target)) closeMenu();
  });
  menu.onclick = e => {
    const button = e.target.closest('button');
    if (!button) return;
    if (button.id === 'resetDock' || button.dataset.edge) save(placement(button.dataset.edge, .5));
    closeMenu();
    if (!panel.open && !document.querySelector('dialog:modal') && byId('connection').hidden) stage.focus({preventScroll:true});
  };
  document.addEventListener('pointerdown', e => {
    hideTip();
    if (!menu.contains(e.target) && !more.contains(e.target)) closeMenu();
  }, true);
  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && !menu.hidden) {
      closeMenu(); e.preventDefault(); e.stopPropagation(); stage.focus({preventScroll:true});
    }
  }, true);
  function tooltip(e) {
    const button = e.target.closest('button');
    if (!button || e.pointerType === 'touch' || panel.open || !menu.hidden) return;
    hideTip();
    timer = setTimeout(() => {
      if (!button.matches(':hover,:focus-visible') || toolbar.inert) return;
      const rect = button.getBoundingClientRect();
      const label = button.title || button.getAttribute('aria-label') || button.textContent.trim();
      const extra = button.querySelector('.btnLabel')?.textContent;
      tip.textContent = ['displayButton','qualityButton'].includes(button.id) && extra ? label+' · '+extra : label;
      tip.hidden = false;
      place(tip,clamp(rect.left+(rect.width-tip.offsetWidth)/2,6,innerWidth-tip.offsetWidth-6),
        rect.bottom+46<innerHeight ? rect.bottom+8 : rect.top-tip.offsetHeight-8);
    },350);
  }
  toolbar.addEventListener('pointerover',tooltip);
  toolbar.addEventListener('focusin',tooltip);
  toolbar.addEventListener('pointerout',hideTip);
  toolbar.addEventListener('focusout',hideTip);
  function sync() {
    const hidden = toolbar.classList.contains('collapsed');
    toolbar.inert = hidden;
    handle.setAttribute('aria-expanded',String(!hidden));
    handle.setAttribute('aria-label',t('tools.handle'));
    if (hidden || !byId('connection').hidden || document.body.classList.contains('direct-locked')) { closeMenu(); hideTip(); }
    clearTimeout(fade);
    handle.classList.remove('idle');
    if (hidden) fade = setTimeout(() => handle.classList.add('idle'),3200);
    layout();
  }
  const changes = new MutationObserver(sync);
  for (const el of [toolbar,byId('connection'),document.body,panel])
    changes.observe(el,{attributes:true,attributeFilter:['class','hidden','open']});
  new MutationObserver(layout).observe(toolbar,{attributes:true,subtree:true,attributeFilter:['hidden']});
  const resize = new ResizeObserver(layout);
  for (const el of [viewer,toolbar,panel,menu,handle]) resize.observe(el);
  for (const b of menu.querySelectorAll('[data-edge]')) b.setAttribute('aria-pressed',String(position.edge === b.dataset.edge));
  sync();

  handle.onpointerdown = e => {
    if (e.button !== 0 || drag || !e.isPrimary) return;
    e.preventDefault();
    closePanel();
    handle.focus({preventScroll:true});
    hold();
    handle.setPointerCapture(e.pointerId);
    drag = {id:e.pointerId,x:e.clientX,y:e.clientY};
  };
  handle.onpointermove = e => {
    if (!drag || drag.id !== e.pointerId) return;
    if (!drag.next && Math.hypot(e.clientX-drag.x,e.clientY-drag.y)<5) return;
    const w = viewer.clientWidth, h = viewer.clientHeight;
    drag.next = nearest(e.clientX,e.clientY,w,h);
    viewer.classList.add('movingTools');
    preview.hidden = false;
    const {edge,pos} = drag.next;
    preview.classList.toggle('side',vertical(edge));
    place(preview,vertical(edge) ? edge === 'left' ? 8 : w-8 : clamp(w*pos,28,w-28),
      vertical(edge) ? clamp(h*pos,28,h-28) : edge === 'top' ? 8 : h-8);
    place(handle,e.clientX-handle.offsetWidth/2,e.clientY-handle.offsetHeight/2);
  };
  function finish(e,cancelled) {
    if (!drag || drag.id !== e.pointerId) return;
    const {next} = drag;
    drag = null;
    viewer.classList.remove('movingTools');
    preview.hidden = true;
    if (cancelled) layout();
    else if (next) save(next);
    else toggle();
    if (!cancelled && byId('connection').hidden) stage.focus({preventScroll:true});
    scheduleHide();
  }
  handle.onpointerup = e => finish(e,false);
  handle.onpointercancel = handle.onlostpointercapture = e => finish(e,true);
  handle.onclick = e => { if (e.detail === 0) toggle(); };
  handle.onkeydown = e => {
    const edge = {ArrowUp:'top',ArrowDown:'bottom',ArrowLeft:'left',ArrowRight:'right'}[e.key];
    if (edge) { e.preventDefault(); save(placement(edge,.5)); }
  };
  handle.oncontextmenu = e => {
    e.preventDefault();
    if (toolbar.inert) toggle();
    toggleMenu();
  };
}
