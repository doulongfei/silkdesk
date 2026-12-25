import { api } from './api.js';
import { binding, label } from './keyboard-shortcuts.js';
import { displayModeControls, getDisplayModeVersion, viewerMatchTarget, windowsDisplayModes } from './display-mode.js';
import { el, segmentedField, selectField } from './panel-fields.js';
import { t } from './i18n.js';

const $ = id => document.getElementById(id);
function formatDisplayMeta(d) {
  const scaleText = Number((d.pixelWidth / d.width).toFixed(2)) + '×';
  return `${d.width} × ${d.height} · ${scaleText}`;
}

function rowIconSvg(d) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  svg.setAttribute('viewBox', '0 0 16 16');
  svg.setAttribute('width', '14');
  svg.setAttribute('height', '14');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.75');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS(ns, 'path');
  path.setAttribute('d', d);
  svg.append(path);
  return svg;
}

export function installDisplayPicker({content, panel, openPanel, closePanel, getDisplay, getHost, getPrefs,
    selectDisplay, beginSelection, isSelectionCurrent, getSelectionGeneration, getCurrent, touchViewer, input,
    load, setHost, setDisplay, connect, zoom, refreshBadges, showToast, save}) {
  let revision = 0;
  let creatingVirtualDisplay = false, disposeModes = () => {}, syncOpenDisplayPanel = null;
  async function openDisplayPanel(trigger = $('displayButton')) {
    if (!openPanel(t('toolbar.display'), trigger, 'display')) return;
    const opening = ++revision;
    const isOpen = () => panel.open && revision === opening && listBox.isConnected;
    const listBox = el('div', null, 'displaySection');
    content.append(listBox);

    const hostSnapshot = getHost();
    const clearDisplayError = () => listBox.querySelectorAll('.displayError').forEach((n) => n.remove());
    const showDisplayError = (msg) => {
      clearDisplayError();
      listBox.append(el('p', msg, 'sub displayError'));
    };

    const renderDisplayList = (hostData) => {
      const nodes = [];
      const activeDisplay = getDisplay();
      for (const [index, d] of (hostData.displays || []).entries()) {
        const isCurrent = d.id === activeDisplay?.id;
        const row = el('div', null, 'displayRow' + (isCurrent ? ' active' : ''));
        const main = el('button', null, 'displayRowMain');
        main.type = 'button';
        main.disabled = isCurrent;
        if (isCurrent) main.setAttribute('aria-current', 'true');
        const info = el('span', null, 'rowInfo');
        info.append(
          el('span', d.name, 'rowTitle'),
          el('span', formatDisplayMeta(d), 'rowMeta'),
        );
        const id = 'screen' + (index + 1);
        const key = !touchViewer && hostData.platform === 'macos' && input.desktopKeys &&
          index < 9 && hostData.displays.length > 1 && binding(input.desktopKeys, id);
        if (d.primary) info.querySelector('.rowTitle').append(el('small', t('ui.primary'), 'primaryScreen'));
        main.append(info);
        if (key?.enabled) main.append(el('kbd', label(key.chord, input.client.mac)));
        main.onclick = () => {
          if (d.id === getDisplay()?.id) return;
          closePanel();
          selectDisplay(d, true);
        };

        const actions = el('div', null, 'displayRowActions');
        if (d.isVirtual) {
          const remove = el('button', null, 'rowIconBtn danger');
          remove.type = 'button';
          remove.title = t('panel.removeVirtual');
          remove.setAttribute('aria-label', t('panel.removeVirtual'));
          remove.append(rowIconSvg('M4.5 4.5l7 7M11.5 4.5l-7 7'));
          remove.onclick = async () => {
            clearDisplayError();
            remove.disabled = true;
            const removalGeneration = getSelectionGeneration();
            try {
              await api('/api/displays/' + encodeURIComponent(d.id), 'DELETE');
              if (!isSelectionCurrent(removalGeneration)) return;
              closePanel();
              if (getDisplay()?.id === d.id) {
                const refreshed = await api('/api/status');
                if (!isSelectionCurrent(removalGeneration)) return;
                setHost(refreshed);
                const fallback = refreshed.displays.find((item) => item.primary) || refreshed.displays[0];
                if (fallback) await selectDisplay(fallback, true);
                else {
                  history.replaceState(null, '', '/');
                  await load();
                }
              }
            } catch (error) {
              remove.disabled = false;
              showDisplayError(error.message);
            }
          };
          actions.append(remove);
        }

        const link = el('a', null, 'rowIconBtn');
        link.href = '/display/' + encodeURIComponent(d.id);
        link.target = '_blank';
        link.rel = 'noopener';
        link.title = t('panel.openNewTab');
        link.setAttribute('aria-label', t('panel.openNamedNewTab', { name: d.name }));
        link.append(rowIconSvg('M5.5 4.5h6v6M11.5 4.5l-7 7'));
        actions.append(link);
        row.append(main, actions);
        nodes.push(row);
      }

      if (hostData.virtualDisplays !== false && !(hostData.displays || []).some((d) => d.isVirtual)) {
        const add = el('button', t('panel.addVirtualRow'), 'addVirtualRow');
        add.type = 'button';
        add.title = t('panel.addVirtualTitle');
        add.disabled = creatingVirtualDisplay;
        add.onclick = async () => {
          if (creatingVirtualDisplay || getCurrent()?.fast) return;
          clearDisplayError();
          creatingVirtualDisplay = true;
          add.disabled = true;
          const creationGeneration = beginSelection();
          closePanel();
          const driverHintTimer =
            hostData.platform === 'windows' && showToast
              ? setTimeout(() => {
                  if (isSelectionCurrent(creationGeneration)) showToast(t('panel.addingVirtualDriver'), 8000);
                }, 1000)
              : null;
          try {
            const created = await api('/api/displays', 'POST', viewerMatchTarget(hostData.platform, { virtual: true }));
            if (!isSelectionCurrent(creationGeneration)) return;
            await selectDisplay(created, true, creationGeneration);
          } catch (error) {
            if (!isSelectionCurrent(creationGeneration)) return;
            if (showToast) showToast(error.message, 5000);
            else showDisplayError(error.message);
          } finally {
            creatingVirtualDisplay = false;
            if (driverHintTimer) clearTimeout(driverHintTimer);
            const activeAdd = content.querySelector('.addVirtualRow');
            if (activeAdd) activeAdd.disabled = false;
          }
        };
        nodes.push(add);
      }
      listBox.replaceChildren(...nodes);
    };

    // Render cached displays immediately on open.
    renderDisplayList(hostSnapshot);

    const showModes =
      hostSnapshot.displayModes !== false &&
      (hostSnapshot.platform !== 'linux' || Boolean(getDisplay()?.isVirtual));
    let modeHost = null;
    const geometryChanged = (a, b) =>
      !a || !b || a.width !== b.width || a.height !== b.height || a.pixelWidth !== b.pixelWidth || a.pixelHeight !== b.pixelHeight;
    const renderModeControls = (hostData) => {
      if (!modeHost || !showModes) return;
      disposeModes();
      modeHost.replaceChildren();
      const generation = getSelectionGeneration();
      const modeChanged = (updated, applied) => {
        const prevDisplay = getDisplay();
        if (!isSelectionCurrent(generation) || prevDisplay?.id !== updated.id) return;
        const resized = geometryChanged(prevDisplay, updated);
        const currentHost = getHost();
        if (currentHost?.displays) {
          setHost({
            ...currentHost,
            displays: currentHost.displays.map((d) => (d.id === updated.id ? updated : d)),
          });
        }
        setDisplay(updated);
        refreshBadges();
        if (!touchViewer && getPrefs() && (applied || resized)) zoom.setViewMode(getPrefs().view);
        if (isOpen()) {
          const activeMeta = listBox.querySelector('.displayRow.active .rowMeta');
          if (activeMeta) activeMeta.textContent = formatDisplayMeta(updated);
        } else if (applied) {
          syncOpenDisplayPanel?.(updated);
        }
        const connState = getCurrent()?.pc?.connectionState;
        if (applied && (updated.reconnectRequired || !getCurrent()?.id || connState === 'failed' || connState === 'disconnected' || connState === 'closed')) return connect();
      };
      if (hostData.platform === 'windows') {
        disposeModes = windowsDisplayModes(modeHost, getDisplay(), modeChanged, () => getCurrent()?.id);
      } else {
        disposeModes = displayModeControls(modeHost, getDisplay().id, modeChanged, hostData);
      }
    };
    syncOpenDisplayPanel = (updated) => {
      if (!isOpen() || getDisplay()?.id !== updated.id) return;
      const activeMeta = listBox.querySelector('.displayRow.active .rowMeta');
      if (activeMeta) activeMeta.textContent = formatDisplayMeta(updated);
      if (!modeHost?.querySelector('fieldset:disabled')) renderModeControls(getHost());
    };
    if (!touchViewer || showModes) {
      content.append(el('div', null, 'panelDivider'));

      const controlsBox = el('div', null, 'controlsSection');
      content.append(controlsBox);
      if (!touchViewer) {
        segmentedField(
          controlsBox,
          t('ui.localScale'),
          [
            ['fit', t('panel.fit')],
            ['actual', t('panel.actual')],
          ],
          zoom.viewMode,
          (mode) => {
            const prefs = getPrefs();
            if (!prefs || (prefs.view === mode && zoom.viewMode === mode)) return;
            prefs.view = mode;
            save();
            zoom.setViewMode(mode);
          },
        );
      }
      if (!touchViewer) {
        const reset = el('button', t('ui.resetScale'), 'panelActionBtn');
        reset.onclick = () => {
          const prefs = getPrefs();
          if (!prefs) return;
          prefs.view = 'fit';
          save();
          zoom.setViewMode('fit');
          closePanel();
        };
        controlsBox.append(reset);
      }
      if (showModes) {
        controlsBox.append(el('p', t('ui.modeHint'), 'sub'));
        modeHost = el('div', null, 'modeHost');
        controlsBox.append(modeHost);
        renderModeControls(hostSnapshot);
      }
    }
    const generation = getSelectionGeneration();
    const listSignature = (h) =>
      JSON.stringify([
        h.virtualDisplays !== false,
        (h.displays || []).map((d) => [d.id, d.name, d.width, d.height, d.pixelWidth, d.pixelHeight, Boolean(d.isVirtual), Boolean(d.primary), Boolean(d.canRestore)]),
      ]);
    const initialSignature = listSignature(hostSnapshot);

    const statusVersion = getDisplayModeVersion();
    let latestHost;
    try {
      latestHost = await api('/api/status');
      if (!isSelectionCurrent(generation) || !isOpen()) return;
      if (statusVersion !== getDisplayModeVersion() || modeHost?.querySelector('fieldset:disabled')) return;
      setHost(latestHost);
    } catch (error) {
      if (isOpen()) listBox.append(el('p', error.message, 'sub'));
      return;
    }
    const prevDisplay = getDisplay();
    if (!prevDisplay) return;
    const latestDisplay = (latestHost.displays || []).find((d) => d.id === prevDisplay.id);
    const resized = Boolean(latestDisplay && geometryChanged(prevDisplay, latestDisplay));
    const displayChanged =
      resized ||
      (latestDisplay &&
        (Boolean(latestDisplay.canRestore) !== Boolean(prevDisplay.canRestore) ||
          Boolean(latestDisplay.isVirtual) !== Boolean(prevDisplay.isVirtual)));
    if (displayChanged) {
      setDisplay(latestDisplay);
      refreshBadges();
      if (!touchViewer && resized && getPrefs()) zoom.setViewMode(getPrefs().view);
    }
    if (listSignature(latestHost) !== initialSignature) {
      renderDisplayList(latestHost);
    }
    if (displayChanged) {
      renderModeControls(latestHost);
    }
  }
  $('displayButton').onclick = () => openDisplayPanel($('displayButton'));

  return { openDisplayPanel, dispose() {
    ++revision;
    disposeModes();
    disposeModes = () => {};
    syncOpenDisplayPanel = null;
  } };
}
