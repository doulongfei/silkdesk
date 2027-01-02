export const I18N_VERSION = 'ea5bf2a7b013';

export const SUPPORTED_LOCALES = [
  'en',
  'zh-Hans',
  'zh-Hant',
  'ja',
  'ko',
  'de',
  'fr',
  'es',
  'pt',
];

const SUPPORTED_SET = new Set(SUPPORTED_LOCALES);
const DEFAULT_CDN_BASE = '/i18n';
const DEFAULT_FETCH_TIMEOUT_MS = 4000;
const STORAGE_PREFIX = 'silkdesk.i18n.';

const EN_DICT = {
  "stage.aria": "Remote desktop",
  "hud.connecting": "Connecting…",
  "hud.waiting": "Waiting…",
  "hud.loss": "{pct}% loss",
  "net.slowHint": "Slow connection",
  "net.slowHintCheckRelay": "Slow connection · Check relay in Stream",
  "net.switchedH264": "Switched to H.264 for smoother playback.",
  "toast.dismiss": "Dismiss",
  "drop.downloads.title": "Downloads",
  "drop.desktop.title": "Desktop",
  "drop.clipboard.title": "Clipboard",
  "drop.default": "Default",
  "drop.copyToDesktop": "Copy to Desktop",
  "drop.copyToFolder": "Copy to {name}",
  "drop.copyToDownloads": "Copy to Downloads",
  "drop.pasteInto": "Drop to paste into {name}",
  "mouse.controls": "Mouse controls",
  "mouse.left.aria": "Left click or hold to drag",
  "mouse.mid.aria": "Middle click or hold to drag",
  "mouse.right.aria": "Right click or hold to drag",
  "keys.special": "Special keys",
  "keys.hide": "Hide keyboard",
  "conn.connecting": "Connecting to your desktop…",
  "conn.connectingTo": "Connecting to {name}…",
  "conn.authPrompt": "Enter access token to connect",
  "conn.authPlaceholder": "Access token",
  "conn.connect": "Connect",
  "conn.badToken": "Incorrect passcode.",
  "conn.switchDirection": "Disconnect and switch",
  "conn.cancel": "Cancel",
  "conn.reconnect": "Reconnect",
  "conn.failed": "Couldn’t connect to the remote desktop.",
  "ai.copy": "Copy for AI",
  "ai.copied": "Copied · Paste to AI",
  "conn.enableDataSaver": "Enable Data Saver",
  "conn.tryH264": "Switch to H.264",
  "conn.diagIce": "Connecting to host…",
  "conn.diagNoVideo": "Connected · waiting for video…",
  "conn.diagDecode": "Connected · starting video…",
  "conn.addVirtual": "Add virtual display",
  "conn.sameDevice": "This is your own desktop. Choose another desktop from the SilkDesk menu.",
  "conn.displayGone": "This display is no longer connected.",
  "conn.needScreenPerm": "Enable Screen Recording on the host to view its desktop.",
  "conn.noDisplay": "No display connected on this device.",
  "conn.activeOtherTab": "This display is active in another tab.",
  "conn.noWebRTC": "This browser does not support WebRTC.",
  "conn.directionSwitched": "Control switched to the other desktop.",
  "conn.lost": "Connection lost.",
  "conn.sessionLocked": "Windows is locked. Unlock it on the host or enable Remote Unlock.",
  "conn.reverseControl": "{name} is controlling this device. Switching will disconnect its remote desktop sessions with this device.",
  "conn.kept": "Existing connection kept.",
  "toolbar.aria": "Desktop controls",
  "toolbar.pin": "Pin toolbar",
  "toolbar.pinTitle": "Pin toolbar (keep visible)",
  "toolbar.unpinTitle": "Unpin toolbar (auto-hide)",
  "toolbar.display": "Display",
  "toolbar.displayTitle": "Display & resolution",
  "toolbar.stream": "Stream",
  "toolbar.streamTitle": "Stream & connection",
  "toolbar.sound": "Sound",
  "toolbar.mute": "Mute remote sound",
  "toolbar.unmute": "Unmute remote sound",
  "toolbar.mouse": "Mouse",
  "toolbar.mouseAria": "Toggle mouse buttons",
  "toolbar.keys": "Keys",
  "toolbar.fullscreen": "Full screen",
  "toolbar.exitFullscreen": "Exit full screen",
  "toolbar.fullscreenAria": "Toggle full screen",
  "toolbar.showControls": "Show controls",
  "toolbar.remoteInput": "Remote text input",
  "panel.displays": "Displays",
  "panel.scale": "Scale",
  "panel.fit": "Fit",
  "panel.actual": "1:1",
  "panel.openNewTab": "Open in new tab",
  "panel.openNamedNewTab": "Open {name} in new tab",
  "panel.removeVirtual": "Remove virtual display",
  "panel.addVirtualRow": "+ Add virtual display",
  "panel.addingVirtualDriver": "Setting up virtual display… approve any Windows driver prompt if shown",
  "panel.addVirtualTitle": "Create a virtual display matched 1:1 to this screen",
  "panel.streamMode": "Mode",
  "panel.auto": "Auto",
  "panel.dataSaver": "Data Saver",
  "panel.streamModeDesc": "Sharp image with best smoothness when possible. Data Saver uses less bandwidth.",
  "panel.statsHud": "Stats HUD",
  "panel.off": "Off",
  "panel.on": "On",
  "panel.sendCad": "Send Ctrl+Alt+Del",
  "sas.requiresUnlock": "Enable Remote Unlock in the Windows SilkDesk app to send Ctrl+Alt+Del.",
  "panel.advanced": "Advanced & diagnostics",
  "panel.codec": "Codec",
  "panel.hdr": "HDR",
  "panel.swapCtrlCmd": "Swap Ctrl / Cmd",
  "panel.automatic": "Automatic",
  "panel.automaticCodec": "Automatic ({codec})",
  "panel.relayFixAction": "Copy AI fix prompt",
  "panel.relayFixCopied": "Copied",
  "wol.section": "Offline devices on this LAN",
  "wol.offline": "Offline",
  "wol.wake": "Wake",
  "time.justNow": "just now",
  "time.minAgo": "{n}m ago",
  "time.hourAgo": "{n}h ago",
  "time.dayAgo": "{n}d ago",
  "wol.sentVia": "Wake packet sent via {host}",
  "wol.failed": "Could not wake device",
  "panel.relayFixPrompt": "Read https://github.com/doulongfei/silkdesk/blob/main/docs/Guide.md and diagnose why SilkDesk on {host} is relayed via {path}{detail}, then help me switch to a direct P2P connection.",
  "mode.retina": "Retina",
  "mode.retinaAria": "Retina scaling",
  "mode.retinaNote": "macOS uses 1× or 2× scaling.",
  "mode.match": "Match my screen",
  "mode.matchSize": "Match my screen ({size})",
  "mode.matchedSize": "Matched ({size})",
  "mode.matchVirtualTitle": "Apply this resolution to the virtual display",
  "mode.matchPhysicalTitle": "Change the resolution on the host Mac’s monitor",
  "mode.restore": "Restore",
  "mode.useVirtual": "Use a virtual display",
  "mode.hostResolution": "Host resolution",
  "transfer.uploadFailed": "Upload failed.",
  "transfer.networkError": "Network error during upload.",
  "transfer.copiedOn": "Copied on {name}",
  "transfer.copy": "Copy",
  "transfer.pasteTo": "Paste to {name}",
  "transfer.paste": "Paste",
  "transfer.downloadLabel": "Download \"{name}\" ({size})",
  "transfer.download": "Download",
  "transfer.fileCount": "{count} files",
  "transfer.queueAria": "File transfers",
  "transfer.queueTitle": "Transfers ({active} active)",
  "transfer.queueDone": "Transfers",
  "transfer.collapse": "Collapse",
  "transfer.expand": "Expand",
  "transfer.cancel": "Cancel",
  "transfer.cancelled": "Cancelled",
  "transfer.emptyFolder": "No files found in dropped folder.",
  "transfer.savedToDownloads": "Saved to Downloads",
  "transfer.savedToDesktop": "Saved to Desktop",
  "transfer.copiedToClipboard": "Copied to remote clipboard",
  "transfer.toastSavedDownloads": "Saved to Downloads · {summary}",
  "transfer.toastSavedDesktop": "Saved to Desktop · {summary}",
  "transfer.toastCopiedClipboard": "Copied to remote clipboard · {summary}",
  "transfer.savedToFolder": "Saved to {name}",
  "transfer.toastSavedFolder": "Saved to {name} · {summary}",
  "transfer.toastPastedInto": "Pasted into {name} · {summary}",
  "transfer.toastPasteManual": "Copied to remote clipboard — press {shortcut}",
  "transfer.etaSeconds": "{s}s left",
  "transfer.etaMinutes": "{m}m {s}s left",
  "transfer.folderProgress": "{name}/ ({done}/{total} files)",
  "transfer.multiProgress": "{count} items ({done}/{total} files)",
  "update.buttonAria": "Update host",
  "update.buttonTitle": "Update host to v{version}",
  "update.panelTitle": "New Version",
  "update.action": "Update Host",
  "update.downloading": "Downloading v{version}… {pct}%",
  "update.verifying": "Verifying update…",
  "update.installing": "Installing & restarting…",
  "update.reconnectingTitle": "Updating host to v{version}…",
  "update.reconnectingSub": "Reconnecting automatically once the host restarts.",
  "update.completedToast": "Host updated to v{version}",
  "update.failed": "Host update failed.",
};

const packs = Object.create(null);
const inFlight = new Map();
const listeners = new Set();
let localeOverride = null;
let currentLang = 'en';
let languageListenerBound = false;

function storageKey(lang) {
  return STORAGE_PREFIX + lang + '.' + I18N_VERSION;
}

function validatePack(obj) {
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) return null;
  const proto = Object.getPrototypeOf(obj);
  if (proto !== Object.prototype && proto !== null) return null;
  const out = Object.create(null);
  let count = 0;
  for (const [k, v] of Object.entries(obj)) {
    if (typeof v !== 'string') return null;
    if (!Object.prototype.hasOwnProperty.call(EN_DICT, k)) continue;
    out[k] = v;
    count++;
  }
  return count > 0 ? out : null;
}

function readCachedPack(lang) {
  try {
    if (typeof localStorage === 'undefined') return null;
    const key = storageKey(lang);
    const raw = localStorage.getItem(key);
    if (!raw) return null;
    const valid = validatePack(JSON.parse(raw));
    if (!valid) {
      localStorage.removeItem(key);
      return null;
    }
    return valid;
  } catch {
    return null;
  }
}

function writeCachedPack(lang, pack) {
  try {
    if (typeof localStorage === 'undefined') return;
    const prefix = STORAGE_PREFIX + lang + '.';
    const key = storageKey(lang);
    const stale = [];
    for (let i = 0; i < localStorage.length; i++) {
      const k = localStorage.key(i);
      if (k && k.startsWith(prefix) && k !== key) stale.push(k);
    }
    for (const k of stale) localStorage.removeItem(k);
    localStorage.setItem(key, JSON.stringify(pack));
  } catch {}
}

function resolveBaseUrl() {
  const custom = typeof globalThis !== 'undefined' ? globalThis.__TAILREMOTE_I18N_BASE__ : null;
  if (typeof custom === 'string' && custom.trim()) {
    return custom.trim().replace(/\/+$/, '');
  }
  return DEFAULT_CDN_BASE;
}

function resolveTimeoutMs() {
  const custom = typeof globalThis !== 'undefined' ? globalThis.__TAILREMOTE_I18N_TIMEOUT_MS__ : null;
  return Number.isFinite(custom) && custom > 0 ? custom : DEFAULT_FETCH_TIMEOUT_MS;
}

const bundledLocales = {};  // Embedded by minify-web.py

function fetchPack(lang) {
  if (Object.hasOwn(bundledLocales, lang)) return Promise.resolve(validatePack(bundledLocales[lang]));
  if (typeof fetch !== 'function') return Promise.resolve(null);
  const existing = inFlight.get(lang);
  if (existing) return existing;
  const url = resolveBaseUrl() + '/' + encodeURIComponent(lang) + '.json?v=' + encodeURIComponent(I18N_VERSION);
  const controller = typeof AbortController === 'function' ? new AbortController() : null;
  let timer = null;
  const promise = (async () => {
    try {
      if (controller) {
        timer = setTimeout(() => controller.abort(), resolveTimeoutMs());
      }
      const res = await fetch(url, controller ? { signal: controller.signal } : undefined);
      if (!res || !res.ok) return null;
      return validatePack(await res.json());
    } catch {
      return null;
    } finally {
      if (timer !== null) clearTimeout(timer);
      inFlight.delete(lang);
    }
  })();
  inFlight.set(lang, promise);
  return promise;
}

function matchSupportedLanguage(raw) {
  if (!raw || typeof raw !== 'string') return null;
  const s = raw.trim();
  if (!s) return null;
  if (SUPPORTED_SET.has(s)) return s;
  const lower = s.toLowerCase();
  if (lower.startsWith('zh')) {
    if (lower.includes('hant') || lower.includes('tw') || lower.includes('hk') || lower.includes('mo')) {
      return 'zh-Hant';
    }
    return 'zh-Hans';
  }
  const base = lower.split(/[-_]/)[0];
  return SUPPORTED_SET.has(base) ? base : null;
}

export function normalizeLanguage(raw) {
  return matchSupportedLanguage(raw) ?? 'en';
}

export function detectBrowserLanguage() {
  if (typeof navigator === 'undefined') return 'en';
  const list = Array.isArray(navigator.languages) && navigator.languages.length
    ? navigator.languages
    : (navigator.language ? [navigator.language] : []);
  for (const raw of list) {
    const matched = matchSupportedLanguage(raw);
    if (matched) return matched;
  }
  return 'en';
}

currentLang = detectBrowserLanguage();
if (currentLang !== 'en') {
  const cached = readCachedPack(currentLang);
  if (cached) packs[currentLang] = cached;
}

// These fork-specific controls must also work offline, without changes to upstream CDN packs.
const streamLabels = {
  "net.slowHintCheckRelay": ["Slow connection · Check Network & performance","网络较慢 · 在「网络与性能」中查看中继状态","網路較慢 · 在「網路與效能」檢視中繼狀態"],
  "ui.quality": ["Picture settings","画面设置","畫面設定"],
  "ui.network": ["Network & performance","网络与性能","網路與效能"],
  "ui.diagnostics": ["Detailed diagnostics","详细诊断","詳細診斷"],
  "ui.mapping": ["Mapping","映射","對應"],
  "ui.shortcuts": ["Shortcuts","快捷键","快速鍵"],
  "ui.direct": ["Send keys","直接发送","直接傳送"],
  "ui.diag": ["Diagnostics","诊断","診斷"],
  "ui.clip": ["Clipboard","剪贴板","剪貼簿"],
  "ui.files": ["Files","文件传输","檔案傳輸"],
  "ui.tasks": ["View transfers","查看传输任务","查看傳輸工作"],
  "ui.emptyTasks": ["No transfers","暂无传输任务","沒有傳輸工作"],
  "ui.resume": ["Keep this tab open to resume interrupted transfers.","保留当前标签页，断线后可在原页面续传。","保留目前分頁，斷線後可在原頁面續傳。"],
  "ui.sync": ["Sync settings","同步设置","同步設定"],
  "ui.primary": ["Main","主屏","主螢幕"],
  "ui.localScale": ["Browser scaling","浏览器缩放","瀏覽器縮放"],
  "ui.resetScale": ["Reset to fit","恢复适应窗口","恢復符合視窗"],
  "ui.modeHint": ["Changing the remote desktop resolution can move windows.","下方调整远程桌面分辨率，可能改变窗口布局。","下方調整遠端桌面解析度，可能改變視窗配置。"],
  "ui.quick": ["Quick actions","快捷操作","快速操作"],
  "ui.interface": ["Toolbar & appearance","工具栏与外观","工具列與外觀"],
  "ui.session": ["Session","当前会话","目前工作階段"],
  "ui.copyStats": ["Copy diagnostics","复制诊断信息","複製診斷資訊"],
  "ui.copiedStats": ["Diagnostics copied","已复制诊断信息","已複製診斷資訊"],
  "ui.quickKeys": ["Quick keys","快捷按键","快捷按鍵"],
  "ui.copyFailed": ["Could not copy. Check clipboard permission.","复制失败，请检查剪贴板权限。","複製失敗，請檢查剪貼簿權限。"],
  "ui.wait": ["Waiting for a sample…","等待采样…","等待取樣…"],
  "ui.confirmUpdate": ["Updating the host interrupts sessions. Finish file transfers first. Continue?","更新被控端将中断连接。请先完成文件传输。继续更新？","更新被控端將中斷連線。請先完成檔案傳輸。繼續更新？"],
  "shield.confirm.lock": ["Lock the Mac for everyone? Unlock with macOS credentials.","锁定被控 Mac 的系统桌面？所有用户都会受到影响，解锁需要 macOS 凭据。","鎖定被控 Mac 的系統桌面？所有使用者都會受影響，解鎖需要 macOS 憑證。"],
  "tools.more": ["More", "更多", "更多"],
  "tools.reset": ["Reset toolbar to top center", "恢复顶部居中", "恢復頂部置中"],
  "tools.dock": ["Dock toolbar", "停靠位置", "停靠位置"],
  "tools.top": ["Top", "顶部", "頂部"],
  "tools.bottom": ["Bottom", "底部", "底部"],
  "tools.left": ["Left", "左侧", "左側"],
  "tools.right": ["Right", "右侧", "右側"],
  "tools.theme": ["Appearance", "外观", "外觀"],
  "tools.system": ["System", "跟随系统", "跟隨系統"],
  "tools.dark": ["Dark", "深色", "深色"],
  "tools.light": ["Light", "浅色", "淺色"],
  "tools.handle": ["Toggle controls · drag to dock", "展开或收起工具栏 · 拖动停靠", "展開或收起工具列 · 拖動停靠"],
  "clip.title": ["Clipboard", "剪贴板", "剪貼簿"],
  "clip.mode": ["Sync direction", "同步方向", "同步方向"],
  "clip.both": ["Both directions", "双向同步", "雙向同步"],
  "clip.sendOnly": ["This device → Mac", "本机 → 远程 Mac", "本機 → 遠端 Mac"],
  "clip.receiveOnly": ["Mac → this device", "远程 Mac → 本机", "遠端 Mac → 本機"],
  "clip.off": ["Off", "关闭", "關閉"],
  "clip.text": ["Text", "纯文本", "純文字"],
  "clip.html": ["Rich text", "富文本", "格式化文字"],
  "clip.image": ["Images", "图片和截图", "圖片與截圖"],
  "clip.pickFiles": ["Choose files", "选择文件", "選擇檔案"],
  "clip.pickFolder": ["Choose folder", "选择文件夹", "選擇資料夾"],
  "clip.needFiles": ["Only a name or a file reference is available. Choose or drag files, or paste as plain text for names.", "只读到文件名或引用。请选择或拖入文件。如需文件名，请用纯文本粘贴。", "只讀到檔名或參照。請選擇或拖入檔案。如需檔名，請使用純文字貼上。"],
  "clip.scan": ["Reading folder contents…", "正在读取文件夹内容…", "正在讀取資料夾內容…"],
  "clip.scanFailed": ["Could not read the complete selection. Choose or drag the files again.", "无法完整读取，请重新选择或拖入文件。", "無法完整讀取，請重新選擇或拖入檔案。"],
  "clip.retryFiles": ["Retry failed", "重试失败项", "重試失敗項"],
  "clip.unconfirmed": ["Transfer unconfirmed. Check the destination before pasting again.", "传输结果未确认，请检查目标目录再粘贴。", "傳輸結果未確認，請檢查目標資料夾再貼上。"],
  "clip.files": ["Files and folders", "文件和文件夹", "檔案與資料夾"],
  "clip.send": ["Send local clipboard", "发送本机剪贴板", "傳送本機剪貼簿"],
  "clip.pull": ["Get Mac clipboard", "获取远程剪贴板", "取得遠端剪貼簿"],
  "clip.paste": ["Paste on Mac", "粘贴到远程", "貼到遠端"],
  "clip.plain": ["Paste as plain text", "粘贴为纯文本", "貼上純文字"],
  "clip.detail": ["Sending updates the Mac clipboard. Pasting also inserts it into the active app. Use the paste shortcut for files. Download Finder folders as ZIP files.", "发送仅更新远程剪贴板。粘贴会插入当前应用。传文件请用粘贴快捷键，访达文件夹可按需下载为 ZIP。", "傳送只會更新遠端剪貼簿。貼上會插入目前的應用程式。傳檔請用貼上快捷鍵，Finder 資料夾可下載為 ZIP。"],
  "clip.received": ["Copied to this device", "已复制到本机", "已複製到本機"],
  "clip.copy": ["Select and copy this text", "请选中并复制文字", "請選取並複製文字"],
  "clip.read": ["Clipboard unavailable. Paste manually to send.", "无法读取本机内容，可手动粘贴到剪贴板。", "無法讀取本機內容，可手動貼到剪貼簿。"],
  "clip.disabled": ["This transfer is off in Clipboard settings.", "剪贴板设置已关闭此类传输", "剪貼簿設定已關閉此類傳輸"],
  "clip.retry": ["Clipboard sync paused. Get the Mac clipboard manually.", "未能自动同步，请手动获取远程剪贴板", "無法自動同步，請手動取得遠端剪貼簿"],
  "clip.empty": ["No supported content to paste", "没有可粘贴的内容或格式不受支持", "沒有可貼上的內容或格式不支援"],
  "clip.limit": ["Text limit 2 MiB, PNG limit 20 MiB", "文字上限 2 MiB，PNG 上限 20 MiB", "文字上限 2 MiB，PNG 上限 20 MiB"],
  "clip.changed": ["Clipboard changed. Paste again.", "内容已变化，请重新粘贴", "內容已變更，請重新貼上"],
  "clip.pending": ["Waiting for the destination app. Check it before retrying.", "请先确认目标应用是否已接收文件，再决定是否重试", "請先確認目標應用程式是否已接收檔案，再決定是否重試"],
  "clip.failed": ["Clipboard transfer failed. Try again.", "剪贴板传输失败，请重试", "剪貼簿傳輸失敗，請重試"],
  "view.switching": ["Switching displays…", "正在切换屏幕…", "正在切換螢幕…"],
  "view.slow": ["Still switching. Input paused.", "切换较慢，输入已暂停", "切換較慢，輸入已暫停"],
  "view.back": ["Switch back", "切回原屏", "切回原螢幕"],
  "shield.title": ["Privacy screen", "隐私屏", "隱私螢幕"],
  "shield.off": ["Privacy screen off", "隐私屏未开启", "隱私螢幕未開啟"],
  "shield.covering": ["Checking all displays. Input paused.", "正在检查所有显示器，远程输入已暂停", "正在檢查所有顯示器，遠端輸入已暫停"],
  "shield.protected": ["{count}/{total} desktops covered", "已遮挡 {count}/{total} 个桌面", "已遮擋 {count}/{total} 個桌面"],
  "shield.ending": ["Removing privacy screen…", "正在解除遮挡…", "正在解除遮擋…"],
  "shield.systemLocked": ["Mac locked. Coverage will be rechecked after unlock.", "Mac 已锁定，解锁后将重新检查遮挡。", "Mac 已鎖定，解鎖後將重新檢查遮擋。"],
  "shield.locking": ["Waiting for Mac lock…", "正在等待 Mac 锁屏…", "正在等待 Mac 鎖定…"],
  "shield.lockFailed": ["Mac lock unconfirmed. Check the Mac.", "无法确认锁屏，请在 Mac 本机检查", "無法確認鎖定，請在 Mac 本機檢查"],
  "shield.failed": ["Cover failed. Check the Mac and the local exit shortcut.", "遮挡失败，请在 Mac 检查辅助程序及退出快捷键", "遮擋失敗，請在 Mac 檢查輔助程式及離開快速鍵"],
  "shield.unknown": ["Privacy status unconfirmed. Avoid sensitive content.", "遮挡状态未确认，请勿显示敏感内容", "遮擋狀態未確認，請勿顯示敏感內容"],
  "shield.pending": ["Waiting for Mac…", "正在等待 Mac 确认…", "正在等待 Mac 確認…"],
  "shield.unavailable": ["Privacy controls disabled on Mac", "Mac 已禁用隐私屏控制", "Mac 已停用隱私螢幕控制"],
  "shield.enable": ["Cover all displays", "遮挡所有显示器", "遮擋所有顯示器"],
  "shield.disable": ["Remove cover", "解除遮挡", "解除遮擋"],
  "transfer.unknown": ["Check the Mac before pasting again. The previous result is unknown.", "提交结果未确认，请先检查 Mac，避免重复粘贴。", "提交結果未確認，請先檢查 Mac，避免重複貼上。"],
  "shield.muteWarning": ["Check the Mac output. Mute or restore was not confirmed.", "静音或恢复未确认，请检查 Mac 输出设备。", "靜音或還原未確認，請檢查 Mac 輸出裝置。"],
  "shield.mute": ["Mute Mac speakers", "将 Mac 静音", "將 Mac 靜音"],
  "shield.restore": ["Restore Mac audio", "恢复 Mac 声音", "恢復 Mac 聲音"],
  "shield.muted": ["Mac already muted", "Mac 已静音", "Mac 已靜音"],
  "shield.macLock": ["Lock Mac", "锁定 Mac", "鎖定 Mac"],
  "shield.disconnect": ["Disconnect this viewer", "断开当前连接", "中斷目前連線"],
  "shield.primary": ["Main display", "主屏", "主螢幕"],
  "shield.screen": ["Display", "显示器", "螢幕"],
  "shield.partial": ["{count}/{total} verified. Input paused.", "仅确认 {count}/{total} 个桌面，输入已暂停", "僅確認 {count}/{total} 個桌面，輸入已暫停"],
  "shield.recovering": ["Replacing privacy helper. Input paused.", "正在切换备用遮罩，输入已暂停", "正在切換備用遮罩，輸入已暫停"],
  "shield.disconnecting": ["Viewer disconnected. Waiting for Mac…", "本地已断开，等待 Mac 确认…", "本機已中斷，等待 Mac 確認…"],
  "shield.end.localOnly": ["Viewer disconnected. Mac did not confirm. The reconnect window may still apply.", "本地已断开，Mac 未确认，可能仍在等待重连", "本機已中斷，Mac 未確認，可能仍在等待重連"],
  "shield.end.locked": ["Disconnected. Mac lock confirmed.", "已断开，Mac 已确认锁定", "已中斷，Mac 已確認鎖定"],
  "shield.end.shared": ["Disconnected. Other sessions are active or reconnecting.", "已断开，其他会话仍在线或等待重连", "已中斷，其他工作階段仍在線或等待重連"],
  "shield.end.unconfirmed": ["Disconnected. Check the Mac lock locally.", "已断开，锁屏未确认，请在 Mac 本机检查", "已中斷，鎖定未確認，請在 Mac 本機檢查"],
  "shield.end.ended": ["Mac confirmed disconnection.", "Mac 已确认断开连接", "Mac 已確認中斷連線"],
  "shield.disconnected": ["Remote session ended", "远程连接已结束", "遠端連線已結束"],
  "shield.info": ["Local input stays enabled. System windows may appear above the cover.", "本机键鼠仍可用，系统窗口可能覆盖遮罩。", "本機鍵鼠仍可用，系統視窗可能覆蓋遮罩。"],
  "shield.shared": ["Another session is active or reconnecting. Shared controls are limited.", "其他会话在线或等待重连，部分操作暂不可用。", "其他工作階段在線或等待重新連線，部分操作暫不可用。"],
  "shield.auto": ["Automatic protection is managed on the Mac.", "自动遮挡已开启，请在 Mac 上管理。", "自動遮擋已開啟，請在 Mac 上管理。"],
  "shield.confirm.disable": ["Show the desktop on the physical displays now?", "立即在本机显示器上显示桌面？", "立即在本機顯示器上顯示桌面？"],
  "shield.confirm.disconnect": ["End this connection? The last protected session may lock the Mac.", "断开当前连接？最后一个受保护会话结束时可能锁定 Mac。", "中斷目前連線？最後一個受保護工作階段結束時可能鎖定 Mac。"],
  "keys.developer": ["Developer", "开发者", "開發者"],
  "keys.action.nextWindow": ["Next window · ⌘ `", "同应用下一窗口 · ⌘ `", "同一程式下一視窗 · ⌘ `"],
  "keys.action.reload": ["Reload · ⌘ R", "刷新 · ⌘ R", "重新整理 · ⌘ R"],
  "keys.action.minimize": ["Minimize · ⌘ M", "最小化 · ⌘ M", "最小化 · ⌘ M"],
  "keys.action.hideApp": ["Hide app · ⌘ H", "隐藏应用 · ⌘ H", "隱藏應用程式 · ⌘ H"],
  "keys.esc.always": ["Always send", "始终发送", "一律傳送"],
  "keys.esc.auto": ["Fallback only", "仅捕获受限时", "僅在擷取受限時"],
  "keys.esc.hint": ["Applies to this shortcut. Toolbar Esc is always available.", "此策略只影响右侧组合键。工具栏 Esc 始终可用。", "只影響右側組合鍵。工具列 Esc 一律可用。"],
  "keys.systemRisk": ["Your OS may keep this shortcut.", "本机系统可能拦截此组合键。", "本機系統可能攔截此快速鍵。"],
  "keys.browserRisk": ["The browser may handle this shortcut first.", "浏览器可能优先处理这个快捷键。", "瀏覽器可能優先處理此快速鍵。"],
  "keys.cycleRisk": ["This binding takes priority over continuous app switching.", "此绑定优先于按住连续切换。", "此綁定優先於按住連續切換。"],
  "keys.migrateCycle": ["Use continuous switching instead", "改为按住连续切换", "改為按住連續切換"],
  "keys.altHint": ["Windows may keep Alt + Tab. You can send ⌘ Tab from the toolbar.", "Windows 可能保留 Alt + Tab，可用工具栏发送 ⌘ Tab。", "Windows 可能保留 Alt + Tab，可用工具列傳送 ⌘ Tab。"],
  "keys.cycleHint": ["While cycling, use ← → to select and Esc or the period key to cancel.", "连续切换时用 ← → 选择，按 Esc 或句号键取消。", "連續切換時用 ← → 選擇，按 Esc 或句號鍵取消。"],
  "keys.cycleBlocked": ["Continuous switching is disabled for", "以下按键受映射或保护设置影响，无法连续切换", "以下按鍵受對應或保護設定影響，無法連續切換"],
  "keys.lockConfirm": ["Lock the remote Mac now?", "立即锁定远程 Mac 屏幕？", "立即鎖定遠端 Mac 螢幕？"],
  "keys.quitConfirm": ["Quit the active app on the remote Mac?", "退出远程 Mac 的当前应用？", "結束遠端 Mac 的目前應用程式？"],
  "keys.localIme": ["Type using local IME", "使用本机输入法", "使用本機輸入法"],
  "keys.sendText": ["Send text to Mac", "发送文本到 Mac", "傳送文字到 Mac"],
  "keys.localImeHint": ["Compose one line here, then click Send. Up to 256 characters. Cleared on close or focus loss.", "先在这里完成选字，再点击发送。限单行 256 个字符，关闭面板或窗口失焦即清空。", "在此完成選字後按傳送。限單行 256 個字元，關閉面板或視窗失焦即清空。"],
  "keys.resumeFull": ["Resume immersive fullscreen", "恢复沉浸全屏", "恢復沉浸全螢幕"],
  "keys.appLegacy": ["Sent to an older host, no individual confirmation.", "已发往旧版主机，不支持逐次确认。", "已送往舊版主機，無法逐次確認。"],
  "keys.reconnecting": ["Reconnecting. Input is paused.", "正在重连，已暂停输入。", "正在重新連線，已暫停輸入。"],
  "keys.reenter": ["Click capture again to start a new fullscreen session.","请再次点全屏捕获，以新全屏会话启用键盘锁定。","請再次點全螢幕擷取，啟動新的全螢幕工作階段。"],
  "keys.custom": ["Custom","自定义","自訂"],
  "keys.layout": ["Layout","键盘预设","鍵盤預設"],
  "keys.safe": ["Safe switching","安全切换","安全切換"],
  "keys.holdCmd": ["Hold Command","保持 Command","保持 Command"],
  "keys.both": ["Both Alt keys","左右 Alt 对称","左右 Alt 對稱"],
  "keys.protect": ["Reserve right Alt","保护右 Alt","保護右 Alt"],
  "keys.left": ["Left","左","左"],
  "keys.right": ["Right","右","右"],
  "keys.bindings": ["Viewer shortcuts","全屏与切屏快捷键","全螢幕與切換螢幕快速鍵"],
  "keys.recordHint": ["Click a combination to record. Include Ctrl, Alt or Win. Esc cancels. Number keys also match keypad digits.","点组合键开始录制，需含 Ctrl、Alt 或 Win。Esc 取消。数字键兼容小键盘数字。","點組合鍵開始錄製，需含 Ctrl、Alt 或 Win。Esc 取消。數字鍵相容數字鍵盤。"],
  "keys.restoreAll": ["Use minimal shortcuts","使用精简快捷键","使用精簡快速鍵"],
  "keys.invalid": ["Try another chord","请换一组按键","請換一組按鍵"],
  "keys.duplicate": ["Already assigned to","已分配给","已分配給"],
  "keys.record": ["Record shortcut","录制快捷键","錄製快速鍵"],
  "keys.recording": ["Press keys…","请按键…","請按鍵…"],
  "keys.reset": ["Reset","恢复默认","恢復預設"],
  "keys.shadows": ["Overrides","占用远端","佔用遠端"],
  "keys.noDisplay": ["Inactive for this display count","当前屏幕数量不足，按键透传","目前螢幕數量不足，按鍵傳送至遠端"],
  "keys.fallback": ["fallback","备用","備用"],
  "keys.action.fullscreen": ["Fullscreen","全屏","全螢幕"],
  "keys.action.previous": ["Previous display","上一屏","上一個螢幕"],
  "keys.action.next": ["Next display","下一屏","下一個螢幕"],
  "keys.action.keyboardPanel": ["Keyboard","键盘面板","鍵盤面板"],
  "keys.action.escape": ["Send Esc","发送 Esc","傳送 Esc"],
  "keys.action.previousApp": ["Quick switch","快速切换上一应用","快速切換上一個應用程式"],
  "keys.action.spotlight": ["Spotlight · ⌘ Space","聚焦搜索 · ⌘ Space","Spotlight · ⌘ Space"],
  "keys.action.missionControl": ["Mission Control · ⌃ ↑","调度中心 · ⌃ ↑","指揮中心 · ⌃ ↑"],
  "keys.alternatives": ["macOS alternate shortcuts","macOS 系统快捷键替代","macOS 系統快速鍵替代"],
  "keys.reserved": ["Optional. Enable only what you need. The right button records a local shortcut. VoiceOver may reserve ⌃ ⌥.", "按需勾选。左侧是远端操作，右侧录制本机按键。VoiceOver 可能占用 ⌃ ⌥。", "按需勾選。左側是遠端操作，右側錄製本機按鍵。VoiceOver 可能占用 ⌃ ⌥。"],
  "keys.hiddenDisplay": ["Saved for a disconnected display. Pick another shortcut.", "此绑定为未连接的显示器保留，请选用其他按键。", "此綁定為未連接的顯示器保留，請選用其他按鍵。"],
  "keys.spaceConflict": ["Input sources may use this shortcut. Try ⌃ ⌥ P.", "本机输入法可能占用此键，建议改为 ⌃ ⌥ P。", "本機輸入法可能佔用此鍵，建議改為 ⌃ ⌥ P。"],
  "keys.action.appWindows": ["App windows · ⌃ ↓","应用窗口 · ⌃ ↓","應用程式視窗 · ⌃ ↓"],
  "keys.action.desktopLeft": ["Space left · ⌃ ←","左侧桌面 · ⌃ ←","左側桌面 · ⌃ ←"],
  "keys.action.desktopRight": ["Space right · ⌃ →","右侧桌面 · ⌃ →","右側桌面 · ⌃ →"],
  "keys.action.inputSource": ["Input source · ⌃ Space","切换输入法 · ⌃ Space","切換輸入法 · ⌃ Space"],
  "keys.action.appFullscreen": ["App fullscreen · ⌃ ⌘ F","应用全屏 · ⌃ ⌘ F","應用程式全螢幕 · ⌃ ⌘ F"],
  "keys.action.captureMenu": ["Screenshot menu · ⇧ ⌘ 5","截屏面板 · ⇧ ⌘ 5","截圖面板 · ⇧ ⌘ 5"],
  "keys.action.capture": ["Capture","临时捕获","暫時擷取"],
  "keys.action.release": ["Release & exit","释放并退出","釋放並退出"],
  "keys.unsaved": ["Session only. Storage unavailable.","浏览器存储不可用，设置仅本次生效。","瀏覽器儲存空間無法使用，設定僅本次有效。"],
  "keys.once": ["⌃ Next key","⌃ 临时 Control","⌃ 暫時 Control"],
  "keys.armed": ["Next key uses Mac Control","下一个按键将附带 Mac Control","下一個按鍵將附帶 Mac Control"],
  "keys.diagnostics": ["Keyboard diagnostics","键盘诊断","鍵盤診斷"],
  "keys.localOnly": ["Local test only. Nothing sent.","本地测试，不发送按键","本機測試，不傳送按鍵"],
  "keys.noMatch": ["No viewer shortcut","未命中本地快捷键","未符合本機快速鍵"],
  "keys.testSend": ["Send a test Esc to Mac","向 Mac 发送测试 Esc","向 Mac 傳送測試 Esc"],
  "keys.sent": ["Esc sent on the input channel. Check the Mac for the result.","Esc 已通过输入通道发送，执行结果请在 Mac 查看。","Esc 已透過輸入通道傳送，執行結果請在 Mac 查看。"],
  "keys.notSent": ["Input channel unavailable","输入通道不可用","輸入通道無法使用"],
  "keys.sendEscape": ["Send Esc to Mac", "发送 Esc 到 Mac", "傳送 Esc 到 Mac"],
  "keys.remote": ["Send directly to Mac", "直接发送到 Mac", "直接傳送到 Mac"],
  "keys.title": ["Keyboard", "键盘", "鍵盤"],
  "keys.off": ["Enter fullscreen from SilkDesk to request capture.", "用 SilkDesk 全屏按钮申请捕获键盘。", "用 SilkDesk 全螢幕按鈕申請擷取鍵盤。"],
  "keys.macNative": ["Exit macOS fullscreen (⌃ ⌘ F), then use SilkDesk fullscreen.", "请先退出 macOS 全屏（⌃ ⌘ F），再使用 SilkDesk 网页全屏。", "請先離開 macOS 全螢幕（⌃ ⌘ F），再使用 SilkDesk 網頁全螢幕。"],
  "keys.macRecordHint": ["Click to record a shortcut with ⌃ Control, ⌥ Option or ⌘ Command. Esc cancels.", "点击录制，需含 ⌃ Control、⌥ Option 或 ⌘ Command。Esc 取消。", "點擊錄製，需含 ⌃ Control、⌥ Option 或 ⌘ Command。Esc 取消。"],
  "keys.optionHint": ["Hold Option and press Tab to cycle apps on the remote Mac. Add Shift to reverse. Release Option to choose. Custom bindings take priority. ⌘ Tab may stay local.", "按住 ⌥ 连按 Tab 切换远程应用，配合 ⇧ 反向选择，松开 ⌥ 确认。自定义绑定优先。本机可能保留 ⌘ Tab。", "按住 ⌥ 連按 Tab 切換遠端應用程式，搭配 ⇧ 反向選擇，放開 ⌥ 確認。自訂綁定優先。本機可能保留 ⌘ Tab。"],
  "keys.trigger": ["Local", "本机", "本機"],
  "keys.targetApp": ["Remote Mac · Switch app (⌘ Tab)", "远程 Mac · 切换应用 (⌘ Tab)", "遠端 Mac · 切換應用程式 (⌘ Tab)"],
  "keys.appPending": ["Sent. Waiting for host input confirmation.", "已发送，等待主机确认输入。", "已傳送，等待主機確認輸入。"],
  "keys.appReceived": ["Host received the shortcut. Check the remote display.", "主机已接收组合键，请查看远程画面。", "主機已收到組合鍵，請查看遠端畫面。"],
  "keys.appUnknown": ["No host acknowledgment. Check the connection and Accessibility permission.", "未收到主机确认，请检查连接和辅助功能权限。", "未收到主機確認，請檢查連線和輔助使用權限。"],
  "keys.macLimit": ["macOS may keep ⌘ Tab, ⌘ Space and ⌃ ↑. Send them from the panel or enable alternate shortcuts. L / R indicate left and right.", "本机可能保留 ⌘ Tab、⌘ Space 和 ⌃ ↑。可从面板直发或启用备用快捷键。L / R 表示左侧和右侧。", "本機可能保留 ⌘ Tab、⌘ Space 和 ⌃ ↑。可從面板傳送或啟用備用快速鍵。L / R 表示左側和右側。"],
  "keys.native": ["Exit browser fullscreen with F11, then use SilkDesk fullscreen.", "请先按 F11 退出浏览器全屏，再用 SilkDesk 全屏。", "請先按 F11 離開瀏覽器全螢幕，再用 SilkDesk 全螢幕。"],
  "keys.pending": ["Requesting keyboard capture…", "正在申请键盘捕获…", "正在申請鍵盤擷取…"],
  "keys.http": ["HTTP limits keyboard capture. Use toolbar Esc or enable LAN HTTPS on the Mac.", "HTTP 无法锁定键盘。请用工具栏 Esc，或在 Mac 菜单启用局域网 HTTPS。", "HTTP 無法鎖定鍵盤。請用工具列 Esc，或在 Mac 選單啟用區域網路 HTTPS。"],
  "keys.retry": ["Click to restore keyboard capture.", "请点击恢复键盘捕获。", "請點擊恢復鍵盤擷取。"],
  "keys.restoreCapture": ["Restore capture", "恢复键盘捕获", "恢復鍵盤擷取"],
  "keys.suspended": ["Capture paused. Waiting for focus and the remote input channel.", "捕获已暂停，等待窗口聚焦和远程输入通道就绪。", "擷取已暫停，等待視窗聚焦和遠端輸入通道就緒。"],
  "keys.altText": ["AltGr printable text", "AltGr 可打印字符直发", "AltGr 可列印字元直送"],
  "keys.ready": ["Input channel ready", "输入通道就绪", "輸入通道就緒"],
  "keys.waiting": ["Waiting for input channel", "等待输入通道", "等待輸入通道"],
  "keys.disconnected": ["Session disconnected", "会话未连接", "工作階段未連線"],
  "keys.common": ["Common Mac shortcut", "常用 Mac 快捷键", "常用 Mac 快速鍵"],
  "keys.paused": ["Keyboard lock released. Esc may exit fullscreen.", "已释放键盘锁定，Esc 可能退出全屏。", "已釋放鍵盤鎖定，Esc 可能離開全螢幕。"],
  "keys.requested": ["Browser lock requested. Test Esc here.", "已请求浏览器捕获，请实测 Esc。", "已請求瀏覽器擷取，請實測 Esc。"],
  "keys.unavailable": ["Keyboard Lock unavailable. Use toolbar Esc.", "浏览器不支持锁定，请用工具栏 Esc。", "瀏覽器不支援鎖定，請用工具列 Esc。"],
  "keys.rejected": ["Keyboard Lock failed. Use toolbar Esc.", "键盘捕获失败，请用工具栏 Esc。", "鍵盤擷取失敗，請用工具列 Esc。"],
  "keys.secure": ["Secure context", "安全上下文", "安全環境"],
  "keys.acquire": ["Capture in fullscreen", "全屏捕获键盘", "全螢幕擷取鍵盤"],
  "keys.release": ["Release keyboard", "释放键盘", "釋放鍵盤"],
  "keys.capture": ["Capture on fullscreen", "全屏自动捕获", "全螢幕自動擷取"],
  "keys.altTab": ["Left Alt+Tab → ⌘ Tab", "左 Alt+Tab → ⌘ Tab", "左 Alt+Tab → ⌘ Tab"],
  "keys.install": ["Install app", "安装网页应用", "安裝網頁應用程式"],
  "keys.appHint": ["Optional window via Chrome menu → Cast, save, and share → Install page as app.", "独立窗口可在 Chrome 菜单 → 投放、保存和分享 → 将网页安装为应用中开启。", "獨立視窗可在 Chrome 選單中將網頁安裝為應用程式。"],
  "keys.symmetric": ["Both sides · Ctrl → ⌘   Win → ⌃   Alt → ⌥", "双侧预设 · Ctrl → ⌘   Win → ⌃   Alt → ⌥", "雙側預設 · Ctrl → ⌘   Win → ⌃   Alt → ⌥"],
  "keys.default": ["Default", "默认", "預設"],
  "keys.probe": ["Click to test a modifier or Esc locally", "点此测试修饰键或 Esc（仅本地）", "點此測試修飾鍵或 Esc（僅本機）"],
  "keys.limit": ["Windows may keep Win or Alt+Tab. Use Ctrl+Tab with the preset if delivered, or send ⌘ Tab below.", "Windows 可能保留 Win、Alt+Tab。可试用预设的 Ctrl+Tab，或点下方 ⌘ Tab。", "Windows 可能保留 Win、Alt+Tab。可嘗試預設的 Ctrl+Tab，或按下方 ⌘ Tab。"],
  "keys.locked": ["Capture active. Tap Esc for Mac. Hold Esc to exit in Chrome. Some system shortcuts stay local.", "捕获已启用，短按 Esc 发给 Mac，Chrome 长按退出。部分系统键仍留在本机。", "擷取已啟用，短按 Esc 傳給 Mac，Chrome 長按退出。部分系統鍵仍留在本機。"],
  "panel.auto": ["Auto", "自动", "自動"],
  "auto.tier": ["Auto limits · {size}p · {fps} FPS · {cap} Mbps", "自动上限 · {size}p · {fps} FPS · {cap} Mbps", "自動上限 · {size}p · {fps} FPS · {cap} Mbps"],
  "auto.change": ["Last adjustment", "最近调整", "最近調整"],
  "auto.stable": ["Stable link, increased quality", "网络稳定，提升画质", "網路穩定，提升畫質"],
  "auto.buffer": ["Jitter or buffering, reduced quality", "抖动或缓冲偏高，降低画质", "抖動或緩衝偏高，降低畫質"],
  "auto.network": ["Bandwidth or packet loss, reduced quality", "带宽不足或丢包，降低画质", "頻寬不足或丟包，降低畫質"],
  "auto.frames": ["Frame delays, reduced quality", "画面积压，降低画质", "畫面積壓，降低畫質"],
  "auto.rollback": ["Unstable after upgrade, reverted", "升档后不稳定，已回退", "升檔後不穩定，已回退"],
  "auto.paused": ["Adjustment not confirmed, auto changes paused", "调整未确认，已暂停自动调档", "調整未確認，已暫停自動調檔"],
  "panel.lan": ["High quality", "高画质", "高畫質"],
  "panel.lanHint": ["Up to {fps} fps on this display. Stream sizing leaves the Mac desktop unchanged.", "当前屏幕目标上限 {fps} FPS。仅调整串流画面，保留 Mac 桌面布局。", "目前螢幕上限 {fps} FPS。僅調整串流畫面，保留 Mac 桌面配置。"],
  "panel.lanSize": ["Stream size", "串流分辨率", "串流解析度"],
  "panel.lanFps": ["Frame rate limit", "帧率上限", "影格率上限"],
  "panel.lanCap": ["Bitrate limit", "码率上限", "位元率上限"],
  "panel.native": ["Native", "原始分辨率", "原始解析度"],
  "task.download": ["Resumable download", "可续传下载", "可續傳下載"],
  "task.lockPause": ["Lock and pause transfers", "锁定并暂停传输", "鎖定並暫停傳輸"],
  "task.summary": ["{count} transfers · {progress}%", "{count} 个文件任务 · 已传输 {progress}%", "{count} 個檔案工作 · 已傳輸 {progress}%"],
  "task.pause": ["Pause", "暂停", "暫停"],
  "task.resume": ["Resume", "继续", "繼續"],
  "task.paused": ["Paused", "已手动暂停", "已手動暫停"],
  "task.preparing": ["Registering files…", "正在登记文件…", "正在登記檔案…"],
  "task.checking": ["Checking progress…", "正在核对断点…", "正在核對斷點…"],
  "task.network": ["Connection lost · retrying", "连接中断，正在自动重试", "連線中斷，正在自動重試"],
  "task.unlock": ["Waiting for unlock", "等待解锁后续传", "等待解鎖後續傳"],
  "task.target": ["Check the original destination", "请检查原目录或外接磁盘", "請檢查原目錄或外接磁碟"],
  "task.space": ["Free space on the Mac to resume", "请释放 Mac 磁盘空间后继续", "請釋放 Mac 磁碟空間後繼續"],
  "task.choose": ["Choose again", "重新选择", "重新選擇"],
  "task.source": ["Select the original file again", "请重新选择原文件", "請重新選擇原檔案"],
  "task.mismatch": ["The file does not match the original.", "文件与原件不符，未续传。", "檔案與原件不符，未續傳。"],
  "task.confirmSource": ["The saved prefix matches. Continue with this file?", "已传部分校验一致，确认用所选原件继续传输？", "已傳部分校驗一致，確認用所選原件繼續傳輸？"],
  "task.save": ["Choose a location to save again from the start", "无法保存，请重选位置从头下载", "無法儲存，請重選位置從頭下載"],
  "task.saving": ["Saving to disk…", "正在保存到本机…", "正在儲存到本機…"],
  "task.ready": ["Files ready. Focus the destination app.", "文件已传好，请先选中目标应用", "檔案已傳好，請先選取目標應用程式"],
  "task.sendReady": ["Files ready for the Mac clipboard", "文件已传好，等待写入 Mac 剪贴板", "檔案已傳好，等待寫入 Mac 剪貼簿"],
  "task.paste": ["Paste", "粘贴", "貼上"],
  "task.send": ["Send", "发送", "傳送"],
  "task.sent": ["Paste requested", "已发送粘贴操作", "已傳送貼上操作"],
  "task.done": ["Saved locally", "已保存到本机", "已儲存到本機"],
  "task.expired": ["Task or login expired. Start again.", "任务或授权已失效，请重新发起", "工作或授權已失效，請重新發起"],
  "task.invalid": ["File changed or verification failed. Start again.", "文件已变化或校验失败，请重新发起", "檔案已變動或校驗失敗，請重新發起"],
  "lock.title": ["Remote session locked", "远程会话已锁定", "遠端工作階段已鎖定"],
  "lock.code": ["SilkDesk passcode", "输入 SilkDesk 授权码", "輸入 SilkDesk 授權碼"],
  "lock.now": ["Lock this session", "锁定当前会话", "鎖定目前工作階段"],
  "lock.check": ["Checking session…", "正在确认会话状态…", "正在確認工作階段狀態…"],
  "lock.warn": ["Session locks in {seconds}s. Move the pointer to continue.", "{seconds} 秒后锁定，移动鼠标可继续", "{seconds} 秒後鎖定，移動滑鼠可繼續"],
  "lock.hint": ["Use your SilkDesk passcode. No macOS password required.", "请使用 SilkDesk 授权码，无需输入 Mac 登录密码。", "請使用 SilkDesk 授權碼，無需輸入 Mac 登入密碼。"],
  "lock.submit": ["Unlock and reconnect", "解锁并重新连接", "解鎖並重新連線"],
  "lock.reconnect": ["Reconnect", "重新连接", "重新連線"],
  "lock.reopen": ["Reopen page", "重新打开页面", "重新開啟頁面"],
  "lock.reloadWarning": ["Reopening the page may interrupt transfers. Continue?", "重新打开页面可能中断文件传输，继续吗？", "重新開啟頁面可能中斷檔案傳輸，繼續嗎？"],
  "lock.recovering": ["Reconnecting to the Mac…", "正在重新连接被控 Mac…", "正在重新連線被控 Mac…"],
  "lock.offline": ["Cannot reach the Mac. Check your network or HTTPS certificate. Retrying automatically.", "暂时无法连接被控 Mac。请检查网络或 HTTPS 证书，页面会自动重试。", "暫時無法連線被控 Mac。請檢查網路或 HTTPS 憑證，頁面會自動重試。"],
  "lock.timeout": ["The Mac did not respond in time. Retrying automatically.", "等待被控 Mac 响应超时，页面会自动重试。", "等候被控 Mac 回應逾時，頁面會自動重試。"],
  "lock.http": ["Session check failed (HTTP {status}). Retrying automatically.", "会话核验失败（HTTP {status}），页面会自动重试。", "工作階段驗證失敗（HTTP {status}），頁面會自動重試。"],
  "lock.invalid": ["Unexpected session response. Retrying automatically.", "会话状态响应异常，页面会自动重试。", "工作階段狀態回應異常，頁面會自動重試。"],
  "lock.again": ["Still locked. Enter your passcode again.", "会话仍已锁定，请重新输入授权码。", "工作階段仍已鎖定，請重新輸入授權碼。"],
  "lock.wrong": ["Incorrect passcode. Try again.", "授权码错误，请重新输入。", "授權碼錯誤，請重新輸入。"],
  "lock.logout": ["Sign out", "退出登录", "登出"],
  "lock.signingOut": ["Signing out…", "正在退出登录…", "正在登出…"],
  "lock.local": ["Leave this tab only", "仅退出本页", "僅退出此頁"],
  "lock.localConfirm": ["Return to sign-in and stop transfers in this tab? The Mac has not confirmed sign-out.", "返回登录页并停止本页传输？被控 Mac 尚未确认退出登录。", "返回登入頁並停止此頁傳輸？被控 Mac 尚未確認登出。"],
  "lock.localNotice": ["You left this tab. Sign-out on the Mac is unconfirmed. Revoke the session in Sessions on the Mac if needed.", "已退出本页。被控 Mac 尚未确认注销，必要时请在 Mac 的「会话管理」中撤销该会话。", "已退出此頁。被控 Mac 尚未確認登出，必要時請在 Mac 的「工作階段管理」中撤銷該工作階段。"],
  "lock.endConfirm": ["Sign out and stop incomplete transfers? A single-session code cannot be reused.", "结束本次登录并停止未完成的传输？单次临时码将不能再次使用。", "結束這次登入並停止未完成的傳輸？單次臨時碼將不能再次使用。"],
  "lock.temp": ["Enter the original 8-digit code for this session.", "输入本次会话原来的 8 位临时码。", "輸入本次工作階段原來的 8 位臨時碼。"],
  "lock.invite": ["This invite has been used. Open a new invitation or sign in again.", "邀请已使用。请打开新邀请或重新登录。", "邀請已使用。請開啟新邀請或重新登入。"],
  "lock.expired": ["Login expired. Sign in again.", "登录已到期，请重新登录。", "登入已到期，請重新登入。"],
  "lock.ended": ["Session ended. Sign in with a valid code or a new invitation.", "会话已结束。请使用有效授权码或新邀请重新登录。", "工作階段已結束。請使用有效授權碼或新邀請重新登入。"],
  "lock.signIn": ["Return to sign in", "返回登录", "返回登入"],
  "lock.logoutFailed": ["Sign out failed. Check your connection and retry.", "退出失败，请检查网络并重试。", "登出失敗，請檢查網路並重試。"],
  "lock.leave": ["Disconnect", "断开连接", "中斷連線"],
  "lock.unconfirmed": ["This tab is covered. Host lock unconfirmed.", "本页已遮挡，主机锁定尚未确认。", "本頁已遮擋，主機鎖定尚未確認。"],
  "lock.retry": ["Retry lock", "重试锁定", "重試鎖定"],
  "lock.failed": ["Lock failed. Retry.", "锁定失败，请重试", "鎖定失敗，請重試"],
  "lock.rate": ["Too many attempts. Try again later.", "尝试次数过多，请稍后重试", "嘗試次數過多，請稍後重試"],
  "perf.idle": ["Idle", "空闲", "閒置"],
  "perf.simple": ["Compact", "简洁", "精簡"],
  "perf.detail": ["Detailed", "详细", "詳細"],
  "perf.flow": ["Capture / encode / send / receive / decode / present", "采集 / 编码 / 发送 / 接收 / 解码 / 提交显示", "擷取 / 編碼 / 傳送 / 接收 / 解碼 / 呈現"],
  "perf.delay": ["Encode / buffer / decode", "编码 / 缓冲 / 解码", "編碼 / 緩衝 / 解碼"],
  "perf.hostDelay": ["Capture wait / send time", "采集等待 / 排队至发完", "擷取等待 / 排隊至送完"],
  "perf.buffer": ["Jitter / minimum / target buffer", "抖动 / 最低缓冲 / 目标缓冲", "抖動 / 最低緩衝 / 目標緩衝"],
  "perf.discard": ["Coalesced / encoder drops / send drops", "合并 / 编码丢帧 / 发送丢帧", "合併 / 編碼掉幀 / 傳送掉幀"],
  "perf.switch": ["Last fast switch · first frame confirmed", "最近快速切屏 · 首帧确认", "最近快速切換 · 首幀確認"],
  "perf.drop": ["Drops (10s)", "丢帧 (10秒)", "掉幀 (10秒)"],
  "perf.encoder": ["Host encoder", "主机编码器", "主機編碼器"],
  "perf.decoder": ["Browser decoder", "浏览器解码器", "瀏覽器解碼器"],
  "perf.rate": ["Video / target / limit", "视频实收 / 目标 / 上限", "接收 / 目標 / 上限"],
  "perf.history": ["Decode & drops · 10s / 60s", "解码与丢帧 · 近 10 秒 / 60 秒", "解碼與掉幀 · 近 10 秒 / 60 秒"],
  "perf.network": ["Network", "网络", "網路"],
  "perf.target": ["target", "目标", "目標"],
  "perf.drops": ["dropped", "帧丢失", "掉幀"],
  "perf.loss": ["loss", "丢包", "封包遺失"]
};

export function t(key, vars) {
  const table = packs[currentLang];
  const index = currentLang === 'zh-Hans' ? 1 : currentLang === 'zh-Hant' ? 2 : 0;
  const local = Object.prototype.hasOwnProperty.call(streamLabels, key) ? streamLabels[key][index] : null;
  let text = (index ? local : null) ?? (table && table[key]) ?? local ?? (Object.prototype.hasOwnProperty.call(EN_DICT, key) ? EN_DICT[key] : key);
  if (vars) {
    for (const [k, v] of Object.entries(vars)) {
      text = text.replaceAll('{' + k + '}', String(v));
    }
  }
  return text;
}

const appliedText = new WeakMap();
const appliedTitle = new WeakMap();
const appliedPlaceholder = new WeakMap();
const appliedAria = new WeakMap();

export function applyDomI18n(root = document) {
  for (const el of root.querySelectorAll('[data-i18n]')) {
    if (appliedText.has(el) && el.textContent !== appliedText.get(el)) continue;
    const next = t(el.dataset.i18n);
    el.textContent = next;
    appliedText.set(el, next);
  }
  for (const el of root.querySelectorAll('[data-i18n-title]')) {
    if (appliedTitle.has(el) && el.title !== appliedTitle.get(el)) continue;
    const next = t(el.dataset.i18nTitle);
    el.title = next;
    appliedTitle.set(el, next);
  }
  for (const el of root.querySelectorAll('[data-i18n-placeholder]')) {
    if (appliedPlaceholder.has(el) && el.placeholder !== appliedPlaceholder.get(el)) continue;
    const next = t(el.dataset.i18nPlaceholder);
    el.placeholder = next;
    appliedPlaceholder.set(el, next);
  }
  for (const el of root.querySelectorAll('[data-i18n-aria]')) {
    const cur = typeof el.getAttribute === 'function' ? el.getAttribute('aria-label') : undefined;
    if (appliedAria.has(el) && cur !== undefined && cur !== appliedAria.get(el)) continue;
    const next = t(el.dataset.i18nAria);
    el.setAttribute('aria-label', next);
    appliedAria.set(el, next);
  }
}

export function getLanguage() {
  return currentLang;
}

export function onLanguageChange(fn) {
  listeners.add(fn);
  return () => listeners.delete(fn);
}

function notifyListeners(lang) {
  for (const fn of listeners) {
    try { fn(lang); } catch {}
  }
}

function applyDom(lang) {
  if (typeof document !== 'undefined') {
    document.documentElement.lang = lang;
    applyDomI18n(document);
  }
}

function applyTargetLanguage(next) {
  const prev = currentLang;
  currentLang = next;
  if (next === 'en') {
    applyDom('en');
    if (prev !== 'en') notifyListeners('en');
    return Promise.resolve(true);
  }
  if (!packs[next]) {
    const cached = readCachedPack(next);
    if (cached) packs[next] = cached;
  }
  if (packs[next]) {
    applyDom(next);
    if (prev !== next) notifyListeners(next);
    return Promise.resolve(true);
  }
  applyDom('en');
  if (prev !== next) notifyListeners(next);
  return fetchPack(next).then((pack) => {
    if (!pack) return false;
    packs[next] = pack;
    writeCachedPack(next, pack);
    if (currentLang !== next) return false;
    applyDom(next);
    notifyListeners(next);
    return true;
  });
}

export function setLocale(lang) {
  if (lang === null || lang === undefined || lang === '') {
    localeOverride = null;
    return applyTargetLanguage(detectBrowserLanguage());
  }
  localeOverride = normalizeLanguage(lang);
  return applyTargetLanguage(localeOverride);
}

export function initLanguage() {
  const apply = () => applyTargetLanguage(localeOverride || detectBrowserLanguage());
  const pending = apply();
  if (!languageListenerBound && typeof window !== 'undefined') {
    languageListenerBound = true;
    window.addEventListener('languagechange', () => {
      if (!localeOverride) apply();
    });
  }
  return pending;
}

export function localizeError(raw, code, status) {
  if (code === 'vdd-not-installed') {
    return "Virtual display isn't installed yet. Add it in SilkDesk on Windows.";
  }
  if (code === 'reverse-control') {
    return 'Another device is already controlling this host.';
  }
  if (code === 'session-locked') {
    return t('conn.sessionLocked');
  }
  const msg = typeof raw === 'string' ? raw.trim() : '';
  if (!msg) return status ? 'Request failed. Please try again.' : 'File upload failed.';
  if (/\bsha-?256\b/i.test(msg) || /\b[0-9a-f]{64}\b/i.test(msg)) {
    return 'Could not verify the downloaded file. Please try again.';
  }
  if (
    /\bhttp(?:\s+status(?:\s+code)?)?\s+\d{3}\b/i.test(msg) ||
    /\bstatus(?:\s+code)?\s*[:=]?\s*\d{3}\b/i.test(msg)
  ) {
    return 'The host could not complete the request. Please try again.';
  }
  const cleaned = msg
    .replace(/\s*\(\s*(?:-?\d+|0x[0-9a-f]+)\s*\)/gi, '')
    .replace(/\s+\./g, '.')
    .trim();
  if (
    !cleaned ||
    /\b(?:coregraphics|cgerror|kcgerror|osstatus|hresult|nserror|nscocoaerrordomain|errno)\b/i.test(cleaned) ||
    /\b0x[0-9a-f]{4,}\b/i.test(cleaned)
  ) {
    return 'The host could not complete the request. Please try again.';
  }
  return cleaned;
}

export function localizeUnexpectedResponse() {
  return 'Host returned an unexpected response.';
}
