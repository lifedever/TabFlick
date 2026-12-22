// TabFlick Bridge — MV3 service worker
//
// 职责：
//   1. 维护全局标签页 MRU 顺序（最近使用的在前）
//   2. 通过本地 WebSocket 把 MRU 列表推给 Swift helper
//   3. 执行 helper 下发的切换指令
//
// 连接本身不在这里：MV3 的 service worker 空闲 30s 就被回收，被回收后无法
// 主动重连，只能等浏览器事件唤醒 —— 那正是「开完 app 第一次按 ⌃⇥ 不生效」
// 的原因。WebSocket 交给 offscreen document 常驻持有（offscreen.js），
// 这边只通过 runtime 消息收发；消息到达时 SW 会被自动唤醒。

const OFFSCREEN_PATH = "offscreen.html";
const RECONNECT_ALARM = "tabflick-reconnect";
const STORAGE_KEY = "mru";
const META_KEY = "tabMeta";

// 跟着 app 自动更新（reloadForUpdate）：重载会清空 storage.session，MRU 先暂存到 storage.local，
// 重载后 loadMRU 接上。都在 storage.local 里，重载不清。
const MRU_CARRY_KEY = "mruCarry";
const MRU_CARRY_MAX_AGE_MS = 2 * 60 * 1000;
const SELF_RELOAD_KEY = "selfReload";
const SELF_RELOAD_COOLDOWN_MS = 10 * 60 * 1000;

/// 配置的事实源在 macOS app 那边（它有原生设置窗口，且进程一直活着）。
/// 这里的值只是内存里的一份副本：每次连上 helper 都会重新要一份，
/// 所以 service worker 被回收也不会导致两边不一致。
const DEFAULT_SETTINGS = {
  scopeToWindow: true,
  // 标签存活小时数，0 = 不清理。超时未使用的标签由 sweepExpiredTabs 关闭。
  // 默认 0：service worker 重启后 helper 不在线时就是这份默认值，
  // 清理这种破坏性动作的失败方向必须是「不动手」。
  tabLifetimeHours: 0,
  // 收藏的标签 [{url, title}]，连上时核对补齐（ensureFavorites）。
  favorites: [],
};

// 诊断探针 + 降噪（与 offscreen.js 同款）：未捕获的 promise 拒绝把完整
// 堆栈写进 helper 日志，并阻止分支浏览器（夸克）把它渲染成错误卡片。
self.addEventListener("unhandledrejection", (event) => {
  event.preventDefault();
  const reason = event.reason;
  const detail = (reason && (reason.stack || reason.message)) || String(reason);
  // 浏览器退出时挂起的 API 调用会成批拒绝，属正常噪音，不进日志
  if (detail.includes("browser is shutting down")) return;
  send({ type: "log", message: `sw unhandled rejection: ${detail}` });
});

let connected = false;   // offscreen 报上来的连接状态
let mru = [];          // tabId 数组，最近使用的在前，跨窗口全局维护
let mruLoaded = false;
let settings = { ...DEFAULT_SETTINGS };

/// 活标签的元信息影子副本：tabId → {url, title, favIconUrl, incognito}。
///
/// 为什么非要有这么一份：`chrome.tabs.onRemoved` 只给 `(tabId, removeInfo)`，
/// **元信息一个字都没有**，而那一刻标签已经从 tab strip 摘掉，
/// `chrome.tabs.get(tabId)` 直接抛错。要记录「关掉的是什么」，只能提前备份。
///
/// 自动清理不需要它（`sweepExpiredTabs` 是我们主动 remove，victims 在手上），
/// 但用户 ⌘W 关掉的没有这个便利 —— 这份副本是唯一的信息来源。
let tabMeta = {};

// ── MRU 维护 ────────────────────────────────────────────────────────────

// service worker 随时可能被回收，MRU 必须能从 storage.session 恢复。
// storage.session 存在内存里，浏览器关闭即清空，正好符合「本次浏览会话」语义。
//
// 只读一次，同时来的共用这一次：SW 被某个事件唤醒时，常常还有别的事件（连上 helper 后的
// pushMRU）一起来读。各读各的话，后回来的那份是发请求时的旧值，会盖掉先回来那边刚写进去的
// （⌘点击插到第二位的标签就这么丢过）。读失败不缓存，下次再读。
let mruLoading = null;
async function loadMRU() {
  if (mruLoaded) return;
  mruLoading ??= (async () => {
    const stored = await chrome.storage.session.get([STORAGE_KEY, META_KEY]);
    let order = stored[STORAGE_KEY];
    // 影子副本一起恢复 —— SW 被回收后用户关掉的标签，元信息只能来自这里
    let meta = stored[META_KEY];
    if (order === undefined) {
      const carried = await takeCarriedMRU();
      if (carried) {
        ({ order, meta } = carried);
        await chrome.storage.session.set({ [STORAGE_KEY]: order, [META_KEY]: meta });
      }
    }
    mru = order ?? [];
    tabMeta = meta ?? {};
    mruLoaded = true;
  })().catch((error) => {
    mruLoading = null;
    throw error;
  });
  await mruLoading;
}

/// 跟着 app 更新重载之前暂存的 MRU（见 reloadForUpdate）。取一次就删；太久的不要（重载
/// 只要一两秒，放久了多半是重载完浏览器就退了，标签 id 早换了一套）。
async function takeCarriedMRU() {
  const { [MRU_CARRY_KEY]: carried } = await chrome.storage.local.get(MRU_CARRY_KEY);
  if (carried === undefined) return null;
  await chrome.storage.local.remove(MRU_CARRY_KEY);
  const fresh = typeof carried?.at === "number" && Date.now() - carried.at < MRU_CARRY_MAX_AGE_MS;
  if (!fresh || !Array.isArray(carried.mru) || !carried.mru.every(Number.isInteger)) return null;
  const meta = carried.tabMeta && typeof carried.tabMeta === "object" ? carried.tabMeta : {};
  return { order: carried.mru, meta };
}

/// a 是否比 b 新（按数字逐段比，缺位补 0）。
function isNewerVersion(a, b) {
  const x = String(a).split(".").map((n) => parseInt(n, 10) || 0);
  const y = String(b).split(".").map((n) => parseInt(n, 10) || 0);
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) > (y[i] ?? 0);
  }
  return false;
}

/// helper 把这个扩展加载的那个文件夹换成了新版本（扩展随 app 一起更新）：重载自己读新文件。
///
/// 解压加载的扩展重载时从磁盘重读，新加的权限也直接生效（Chrome for Testing 148 实测）。
/// 重载会清空 storage.session，MRU 先暂存到 storage.local，重载后 loadMRU 接上 ——
/// 不然每次 app 更新 ⌃⇥ 的顺序都归零。
///
/// 防反复重载：同一个目标版本 10 分钟内只重载一次。重载完还是旧版本，说明 helper 换的不是
/// 我们加载的那个文件夹，再重载也没用。
async function reloadForUpdate(version) {
  const current = chrome.runtime.getManifest().version;
  if (!isNewerVersion(version, current)) return;
  const { [SELF_RELOAD_KEY]: last } = await chrome.storage.local.get(SELF_RELOAD_KEY);
  if (last?.version === version && Date.now() - last.at < SELF_RELOAD_COOLDOWN_MS) {
    send({ type: "log", message: `self-reload to ${version} skipped: tried at ${new Date(last.at).toISOString()}, still ${current}` });
    return;
  }
  await loadMRU();
  await chrome.storage.local.set({
    [SELF_RELOAD_KEY]: { version, at: Date.now() },
    [MRU_CARRY_KEY]: { mru, tabMeta, at: Date.now() },
  });
  send({ type: "log", message: `self-reload ${current} → ${version}` });
  chrome.runtime.reload();
}

async function persistMRU() {
  await chrome.storage.session.set({ [STORAGE_KEY]: mru, [META_KEY]: tabMeta });
}

async function touchTab(tabId) {
  await loadMRU();
  const i = mru.indexOf(tabId);
  if (i === 0) return;               // 已经在最前，无需变动
  if (i > 0) mru.splice(i, 1);
  mru.unshift(tabId);
  await persistMRU();
  await pushMRU();
}

async function forgetTab(tabId) {
  await loadMRU();
  const i = mru.indexOf(tabId);
  if (i === -1) return;
  mru.splice(i, 1);
  await persistMRU();
  await pushMRU();
}

/// 从当前标签开到后台的新标签（⌘点击、中键、右键「在新标签页中打开链接」）排到 MRU 第二位，
/// ⌃⇥ 按一下就到它，不用先绕到上一个用过的标签。不处理的话它从没激活过，排在列表末尾。
///
/// 认法：没激活、有 opener、开它的正是当前标签（`mru[0]`）—— 浏览器把它摆在当前标签旁边
/// 用的也是 opener。会话恢复、我们自己补开的置顶标签没有 opener，别的后台标签里的脚本
/// 开出来的 opener 不是当前标签，都照旧排末尾。MRU 还空着（扩展刚重载、还没切过标签）时
/// 不知道谁是当前，也不动，否则它会被当成当前标签。连开几个时后开的在前。
async function noteBackgroundOpen(tab) {
  if (tab.active || typeof tab.openerTabId !== "number") return;
  await loadMRU();
  if (mru[0] !== tab.openerTabId || mru.includes(tab.id)) return;
  mru.splice(1, 0, tab.id);
  await persistMRU();
  await pushMRU();
}

/// 把 MRU 顺序连同展示所需的元信息推给 helper。
async function pushMRU() {
  if (!connected) return;
  await loadMRU();

  const allTabs = await chrome.tabs.query({});

  // 清理已关闭的标签页（SW 休眠期间关掉的不会走 onRemoved）。
  // 注意这一步必须对**全部窗口**做：按窗口过滤是展示层的事，
  // 拿过滤后的结果回写 mru 会把其他窗口的历史整段抹掉。
  const aliveIds = new Set(allTabs.map((t) => t.id));
  const cleaned = mru.filter((id) => aliveIds.has(id));
  const mruDirty = cleaned.length !== mru.length;
  if (mruDirty) mru = cleaned;

  // 顺手刷新元信息影子副本 —— 这里是全场唯一一处能同时看到所有标签
  // 全部字段的地方。逐字段比对出脏标记而不是无脑写：storage.session
  // 虽在内存里，几百个标签一份也有上百 KB，而 pushMRU 是高频路径。
  let metaDirty = Object.keys(tabMeta).length !== allTabs.length;
  const nextMeta = {};
  for (const t of allTabs) {
    const entry = {
      url: t.url ?? "",
      title: t.title ?? "",
      favIconUrl: t.favIconUrl ?? "",
      // 无痕标签绝不外传：关闭记录会**落盘**到 app 目录，性质比「关掉一个
      // 标签」严重得多。扩展默认根本拿不到无痕标签，但用户可以在
      // chrome://extensions 打开「在无痕模式下启用」—— 那时这就是唯一防线。
      incognito: t.incognito === true,
      // 关闭时判「关掉的是不是置顶标签」只能靠这份副本（onRemoved 什么都不给）
      pinned: t.pinned === true,
    };
    nextMeta[t.id] = entry;
    const prev = tabMeta[t.id];
    if (!prev || prev.url !== entry.url || prev.title !== entry.title
        || prev.favIconUrl !== entry.favIconUrl || prev.pinned !== entry.pinned) {
      metaDirty = true;
    }
  }
  tabMeta = nextMeta;

  if (mruDirty || metaDirty) await persistMRU();

  if (allTabs.length === 0) return;

  // 始终推全量（所有窗口）：helper 的状态栏菜单要列出全部标签。
  // 「只切换当前窗口」的过滤在 helper 侧做（只作用于切换器），
  // 这里附上 currentWindowId 供它过滤。settings.scopeToWindow 不再
  // 影响推送内容。
  const windowId = await currentWindowId();

  const byId = new Map(allTabs.map((t) => [t.id, t]));

  // 已知顺序优先；从没被激活过的标签页（后台打开的、恢复会话带回来的）排在末尾
  const known = mru.filter((id) => byId.has(id));
  const knownSet = new Set(known);
  const unknown = allTabs.filter((t) => !knownSet.has(t.id)).map((t) => t.id);

  send({
    type: "mru",
    currentWindowId: windowId ?? -1,
    tabs: [...known, ...unknown].map((id) => {
      const t = byId.get(id);
      return {
        id: t.id,
        windowId: t.windowId,
        title: t.title ?? "",
        url: t.url ?? "",
        favIconUrl: t.favIconUrl ?? "",
        // 最近一次被使用的时刻（ms epoch，Chrome 121+）。状态栏菜单的
        // 「X 分钟前」和存活时间判定都以它为准。
        lastAccessed: typeof t.lastAccessed === "number" ? t.lastAccessed : 0,
        // 置顶态，切换器卡片的星标用
        pinned: t.pinned ?? false,
        // 在不在 MRU 里。不在的（从没激活过、或扩展重载后还没切到过）排在末尾只是凑数，
        // 位置不代表先后；从没激活过的 lastAccessed 还是创建时间。helper 拿 MRU 位置校正
        // 时间、给浏览器分组排先后时要跳过它们，否则一个后台标签就把整个浏览器顶到最前。
        inMRU: knownSet.has(t.id),
      };
    }),
  });
}

/// 节流版 pushMRU，给高频事件用。
///
/// onUpdated 会为一个页面加载过程中 title / favicon 的每次变化各触发一遍，
/// SPA 站点实测能在同一秒内打十几次。关键路径（激活、关闭、跨窗口移动）
/// 仍然直接调 pushMRU，不走这里。
let pushTimer = null;
function schedulePush() {
  clearTimeout(pushTimer);
  pushTimer = setTimeout(() => {
    pushTimer = null;
    pushMRU();
  }, 80);
}

/// 最后聚焦的普通窗口的 id。
///
/// 不用 `windows.getLastFocused` —— 它的 `windowTypes` 过滤已废弃，
/// 焦点落在开发者工具窗口时会返回那个窗口。从活动标签页反查更稳。
async function currentWindowId() {
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  return tab?.windowId;
}

// ── 缩略图 ──────────────────────────────────────────────────────────────
//
// captureVisibleTab 只能截「当前可见」的标签页，所以策略是：每次标签页被激活
// 就给它截一张。MRU 列表里的标签页按定义都被激活过，缩略图因此天然齐全。
//
// 两个约束：
//   · captureVisibleTab 有每秒调用次数上限，快速连切会报错 → 用 debounce 压住
//   · chrome:// 和 Web Store 页面截不了 → 静默失败，helper 那边降级显示 favicon

const THUMB_DEBOUNCE_MS = 250;   // 等页面画完，也顺便合并连续切换
/// 缩略图长边上限。**不裁剪**，只等比缩小（见 downscale）。
///
/// 900 不是随手取的：helper 拿这张图当切换器浮层的折射背景（浮层要把背后那块
/// 网页画进自己的视图树，`.glassEffect()` 才折射得到），400 放大到浮层尺寸会糊。
const THUMB_MAX_WIDTH = 900;

let thumbTimer = null;

function scheduleThumbnail(tabId, windowId) {
  clearTimeout(thumbTimer);
  thumbTimer = setTimeout(() => captureThumbnail(tabId, windowId), THUMB_DEBOUNCE_MS);
}

async function captureThumbnail(tabId, windowId) {
  if (!connected) return;
  try {
    const dataUrl = await chrome.tabs.captureVisibleTab(windowId, {
      format: "jpeg",
      quality: 70,
    });
    // 确认这期间用户没又切走 —— 否则会把 B 的截图挂到 A 名下
    const [current] = await chrome.tabs.query({ active: true, windowId });
    if (current?.id !== tabId) return;

    // 带上 url：helper 按 URL 持久化缓存，tabId 浏览器一重启就全变了
    // full:true = 这张图是**完整视口、未裁剪**的。helper 只拿带这个标记的图当
    // 折射背景 —— 磁盘上还缓存着老版本按 400×250 居中裁过的图，比例和覆盖范围
    // 都不对，拿去对齐会得到一块错位的假背景，比没有折射难看得多。
    // 旧扩展不发这个字段，helper 读到 nil 就只当普通缩略图用，向后兼容。
    send({ type: "thumb", tabId, url: current.url ?? "", full: true,
           data: await downscale(dataUrl) });
  } catch (e) {
    // chrome:// 页面、窗口被遮挡、超过频率限制 —— 都是正常跳过。
    // 但错误必须让 helper 日志看得见：之前这里静默吞错，把「SW 的 fetch
    // 不支持 data: URL」这种 100% 失败也吞了，缩略图从来没发出去过一张。
    send({ type: "log", message: `thumb capture failed: ${e}` });
  }
}

/// 原图是整个视口，直接传太大，等比缩到长边 THUMB_MAX_WIDTH。
///
/// **绝对不能裁剪**（以前会按 400×250 居中裁）：helper 拿这张图给切换器浮层当
/// 折射背景，它要按「浮层盖住了窗口的哪一块」去对齐裁切，而对齐的唯一依据就是
/// 这张图**完整覆盖视口**、宽高比和视口一致。裁过的图两个前提都不成立，helper
/// 只能放弃折射降级成模糊。
///
/// 卡片那边不受影响 —— SwiftUI 用 `aspectRatio(.fill)` + `clipShape` 自己裁，
/// 观感和以前一样，只是裁剪从扩展侧挪到了渲染侧。
async function downscale(dataUrl) {
  // 不能用 fetch(dataUrl)：MV3 service worker 的 fetch 只认 http/https，
  // 对 data: URL 直接抛异常。手动 atob 解 base64 是 SW 里的标准做法。
  const base64 = dataUrl.slice(dataUrl.indexOf(",") + 1);
  const raw = atob(base64);
  const bytes = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
  const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/jpeg" }));

  const scale = Math.min(1, THUMB_MAX_WIDTH / bitmap.width);
  const w = Math.max(1, Math.round(bitmap.width * scale));
  const h = Math.max(1, Math.round(bitmap.height * scale));

  const canvas = new OffscreenCanvas(w, h);
  const ctx = canvas.getContext("2d");
  ctx.drawImage(bitmap, 0, 0, w, h);
  bitmap.close();

  const out = await canvas.convertToBlob({ type: "image/jpeg", quality: 0.6 });
  return bytesToBase64(new Uint8Array(await out.arrayBuffer()));
}

function bytesToBase64(bytes) {
  let binary = "";
  const CHUNK = 0x8000;   // 一次 apply 太多参数会爆栈
  for (let i = 0; i < bytes.length; i += CHUNK) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + CHUNK));
  }
  return btoa(binary);
}

// ── 收藏标签（常驻置顶） ─────────────────────────────────────────────────
//
// app 侧维护收藏列表（url + title），每次收到配置就核对一遍：
//   · 该域名一个标签都没有 → 置顶打开（不抢焦点）
//   · 有标签但都没置顶   → 把第一个补成置顶
// 按域名识别：webapp 在站内不断跳转，按完整 URL 匹配会反复开重复标签。
// 只在收到配置时核对（连接建立 / 收藏变更），不做周期性强制 ——
// 用户会话中手动关掉收藏标签是明确意图，等浏览器下次重启再恢复。
//
// 解决的痛点：Chrome 的置顶是窗口级的，关掉带置顶的窗口再退出浏览器，
// 下次启动置顶标签就没了。收藏列表存在 app 侧，跟浏览器会话完全解耦。

let ensuringFavorites = false;

/// 浏览器启动后的安定期：会话恢复（含置顶标签）需要一点时间，核对跑得
/// 太早会「没看到恢复中的置顶 → 再开一个」。onStartup 时设置截止时间，
/// 核对开始前先等到点。
let startupSettleUntil = 0;

/// 我们自己置顶的 tabId：pinned:true 事件里跳过上报，防止「ensure 补置顶
/// → 事件上报 → helper 又添一条」的环。去重不再按域名（同域名允许多个
/// 置顶），这层标记是唯一的防环手段。
const selfPinned = new Set();

/// 我们自己取消置顶的 tabId（helper 的 unpin 命令）：pinned:false 事件里
/// 跳过「用户取消置顶」上报，防止误删同域名的其他置顶记录。
const selfUnpinned = new Set();

/// 是否已经收到过带 favorites 字段的配置。
/// 身份识别完成前 helper 不下发 favorites，这段时间不能跑自动清理 ——
/// 见 sweepExpiredTabs。SW 重启后归零，等下一份完整配置。
let favoritesKnown = false;

/// helper 下发的「待补做取消置顶」域名：用户在 app 里删掉置顶记录时，
/// 这个浏览器不在线，命令没能发出来。下一次核对前先补做。
let pendingUnpinHosts = [];

function hostOf(url) {
  try {
    return new URL(url).host || null;
  } catch {
    return null;
  }
}

async function ensureFavorites() {
  if (ensuringFavorites) return;
  ensuringFavorites = true;
  try {
    const settleWait = startupSettleUntil - Date.now();
    if (settleWait > 0) await new Promise((r) => setTimeout(r, settleWait));

    const favorites = settings.favorites ?? [];
    const allTabsRaw = await chrome.tabs.query({});

    // 先补做离线期间攒下的取消置顶，再做匹配和收编 —— 顺序是关键：
    // 浏览器自己的会话恢复会把这些置顶带回来，先被收编扫描看到的话，
    // 它们又会变成收藏（用户实测：关着浏览器删掉置顶，重开又回来了）。
    const unpinHosts = pendingUnpinHosts;
    pendingUnpinHosts = [];
    const suppressed = new Set();
    if (unpinHosts.length > 0) {
      // 离线删除的置顶：用户早已表态不要它，重启带回来的这份只是会话
      // 恢复的残影 —— 直接**关闭**，不留一个孤零零的普通标签。
      // 唯一例外：它是最后一个标签时关掉会把窗口/浏览器一起带走，
      // 退化为取消置顶。
      let remaining = allTabsRaw.length;
      for (const t of allTabsRaw) {
        const h = hostOf(t.url ?? "");
        if (!t.pinned || !h || !unpinHosts.includes(h)) continue;
        suppressed.add(t.id);
        try {
          if (remaining > 1) {
            markClosing([t.id], "unpin");
            await noteAutoClosed([t]);
            await chrome.tabs.remove(t.id);
            remaining -= 1;
            send({ type: "log", message: `pending unpin: closed ${h}` });
          } else {
            selfUnpinned.add(t.id);
            await chrome.tabs.update(t.id, { pinned: false });
            send({ type: "log", message: `pending unpin: unpinned ${h} (last tab)` });
          }
        } catch (e) {
          send({ type: "log", message: `pending unpin failed (${h}): ${e}` });
        }
      }
      // 现场有没有对应标签都要销账：这次机会已经用掉了
      send({ type: "unpinsApplied", hosts: unpinHosts });
    }

    // allTabs 是取消置顶之前的快照，里面这些标签还写着 pinned:true ——
    // 直接摘出去，别让它们参与匹配或收编
    const allTabs = allTabsRaw.filter((t) => !suppressed.has(t.id));
    // 每个收藏认领一个标签，认领过的不再参与后续匹配。
    // 两遍匹配：先做「最后访问 URL」的精确认领，再做域名兜底 ——
    // 同域名的两个收藏若单遍处理，前一个会把后一个的标签按域名抢走，
    // 后一个又去新开一个重复置顶。
    const claimed = new Set();
    const plan = favorites.map((fav) => {
      const targetUrl = fav.currentUrl || fav.url;
      const exact = allTabs.find((t) => !claimed.has(t.id) && (t.url ?? "") === targetUrl);
      if (exact) claimed.add(exact.id);
      return { fav, match: exact ?? null };
    });
    for (const entry of plan) {
      if (entry.match) continue;
      // 恢复以「最后访问」为准（标签位语义：把上次的会话带回来）。
      // 收藏的常常是登录页，登录后重定向到别的域名 —— 只认原始域名
      // 会「找不到 → 再开一个」，每次重开窗口堆一个重复置顶。
      const targetUrl = entry.fav.currentUrl || entry.fav.url;
      const curHost = hostOf(targetUrl);
      const origHost = hostOf(entry.fav.url);
      const free = (t) => !claimed.has(t.id);
      entry.match =
        (curHost ? allTabs.find((t) => free(t) && hostOf(t.url ?? "") === curHost) : null) ??
        (origHost ? allTabs.find((t) => free(t) && hostOf(t.url ?? "") === origHost) : null);
      if (entry.match) claimed.add(entry.match.id);
    }
    // 第三遍：仍没着落的收藏 ↔ 现场没被认领的**置顶**标签，按序配对。
    // 重启恢复的置顶会因登录重定向漂到别的域名（signin…?callback=flow…），
    // 精确/域名两遍全落空 —— 但一个不认识的置顶标签存在，本身就说明它是
    // 某个收藏的化身，直接收编绑定，绝不再开新的（实测：不配对就双置顶）。
    for (const entry of plan) {
      if (entry.match) continue;
      const stray = allTabs.find((t) => t.pinned && !claimed.has(t.id));
      if (stray) {
        claimed.add(stray.id);
        entry.match = stray;
      }
    }

    for (const { fav, match } of plan) {
      const targetUrl = fav.currentUrl || fav.url;
      try {
        if (match) {
          if (!match.pinned) {
            selfPinned.add(match.id);
            await chrome.tabs.update(match.id, { pinned: true });
            send({ type: "log", message: `favorite re-pinned: ${hostOf(match.url ?? "") ?? "?"}` });
          }
          send({ type: "favoriteBound", id: fav.id, tabId: match.id });
        } else {
          const created = await chrome.tabs.create({ url: targetUrl, pinned: true, active: false });
          // 部分 Chromium 分支（实测：夸克）的 tabs.create 可能不按规范
          // 返回 Tab 对象 —— 读 created.id 会抛 undefined 错。拿不到 id
          // 就跳过绑定，下次核对再收编。
          if (created?.id !== undefined) {
            selfPinned.add(created.id);
            claimed.add(created.id);
            send({ type: "favoriteBound", id: fav.id, tabId: created.id });
          }
          send({ type: "log", message: `favorite restored: ${targetUrl}` });
        }
      } catch (e) {
        send({ type: "log", message: `favorite ensure failed (${fav.url}): ${e}` });
      }
    }

    // 收编：列表之外的置顶标签（程序没运行时用户置顶的）也报给 helper
    // 记为收藏 —— 置顶 = 收藏，双向同步。
    for (const t of allTabs) {
      if (t.pinned && !claimed.has(t.id) && (t.url ?? "").startsWith("http")) {
        send({ type: "pinnedTab", tabId: t.id, url: t.url, title: t.title ?? "",
               favIconUrl: t.favIconUrl ?? "" });
      }
    }
  } finally {
    ensuringFavorites = false;
  }
}

// ── 标签存活时间（Arc 式自动清理） ──────────────────────────────────────
//
// 超过设定时限未被使用的标签自动关闭。判定用 tab.lastAccessed
// （最近一次激活的时刻，Chrome 121+；拿不到该字段的标签一律不动）。
//
// 保护名单（宁可漏清不可错杀）：
//   · pinned  —— 用户固定 = 明确要留。收藏 ⟺ 置顶，所以这条也是收藏的主防线
//   · 收藏域名 —— 收藏此刻没有对应置顶标签时的兜底，见 sweepExpiredTabs
//   · active  —— 各窗口的当前标签。附带效果：每个窗口至少保住一个标签，
//                绝不会把窗口/浏览器整个关掉
//   · audible —— 正在出声（后台放歌算「在用」）
//   · 分组内的标签 —— 进了 tab group 是刻意整理过的
// 另外只在连着 helper 时清理：TabFlick 没在运行就不该动用户的标签。

const LIFETIME_ALARM = "tabflick-lifetime";
const LIFETIME_SWEEP_MINUTES = 5;

async function sweepExpiredTabs() {
  const hours = settings.tabLifetimeHours;
  // favoritesKnown：helper 在**浏览器身份还没识别出来**时下发的配置**不含**
  // favorites 字段（那是防止把别家浏览器的置顶恢复进来），但 tabLifetimeHours
  // 是带着的 —— 中间约 150ms 里我们知道「要清理」却还不知道「哪些是收藏」。
  // 清理是破坏性动作，失败方向必须是「不动手」。
  if (!hours || !connected || !favoritesKnown) return;

  const cutoff = Date.now() - hours * 3600 * 1000;
  const allTabs = await chrome.tabs.query({});

  // 收藏的第二道防线。
  //
  // 主防线是 !t.pinned —— 收藏 ⟺ 浏览器置顶，读的是浏览器自己的标志而不是
  // 另存的一份清单，不会有两份账本漂移。但收藏的标签**确实存在未置顶的瞬间**：
  // ensureFavorites 正要给恢复回来的标签补置顶（re-pinned 那一步）、分支浏览器
  // 的 tabs.create 没照做 pinned、上一轮 ensure 抛错留下个普通标签。清理每 5
  // 分钟跑一次，撞上就把它关了。
  //
  // 关掉不会丢收藏（关闭不算取消置顶，unpinned 上报有 400ms 存活核验），下一轮
  // ensure 会按最后访问的 URL 重开 —— 但「置顶标签自己消失又冒出来」已经够吓人。
  // 只护**当前没有对应置顶标签**的收藏所属域名：收藏正常置顶时它本尊由 !t.pinned
  // 管着，同域名的其他标签该清就清，不搞无差别豁免。
  const pinnedHosts = new Set(
    allTabs.filter((t) => t.pinned).map((t) => hostOf(t.url ?? "")).filter(Boolean)
  );
  const guardedHosts = new Set(
    (settings.favorites ?? [])
      .flatMap((f) => [hostOf(f.currentUrl ?? ""), hostOf(f.url ?? "")])
      .filter((h) => h && !pinnedHosts.has(h))
  );

  const victims = allTabs.filter((t) =>
    !t.active && !t.pinned && !t.audible &&
    !guardedHosts.has(hostOf(t.url ?? "")) &&
    (t.groupId === undefined || t.groupId === -1) &&
    typeof t.lastAccessed === "number" && t.lastAccessed > 0 &&
    t.lastAccessed < cutoff
  );
  if (victims.length === 0) return;

  // 清理留痕：哪些标签、多久没用，都写进 helper 日志，
  // 「我标签怎么没了」必须有处可查。
  // 列到 40 条为止：存活时间可以设到一年，头一次清理可能一口气关掉几百个，
  // 全列出来就是一行几十 KB 的日志，反而没法看。
  const LOG_LIMIT = 40;
  const detail = victims
    .slice(0, LOG_LIMIT)
    .map((t) => `${(t.title || t.url || "?").slice(0, 40)} (idle ${Math.round((Date.now() - t.lastAccessed) / 3600000)}h)`)
    .join("; ")
    + (victims.length > LOG_LIMIT ? `; …另有 ${victims.length - LOG_LIMIT} 个` : "");
  send({ type: "log", message: `lifetime sweep: closing ${victims.length} tab(s) > ${hours}h idle: ${detail}` });

  try {
    // 标记必须先于 remove：onRemoved 是同步触发的，晚一步这批就会被
    // 记成「手动关闭」—— 而「程序替我关的」恰恰是最需要能找回的那类。
    markClosing(victims.map((t) => t.id), "lifetime");
    // ⌘Z 要跳过这批（见 noteAutoClosed），同样必须登记在 remove 之前
    await noteAutoClosed(victims);
    await chrome.tabs.remove(victims.map((t) => t.id));
  } catch (e) {
    send({ type: "log", message: `lifetime sweep failed: ${e}` });
  }
}

// ── 已关闭标签记录 ──────────────────────────────────────────────────────
//
// 关掉的标签连同「为什么关的」一起上报给 helper 存档，用户能从状态栏找回来。
//
// 原因分五类，判定手法照搬同文件里 selfPinned / selfUnpinned 那套「自己动手
// 前先打标记」：
//   · lifetime / switcher / unpin —— 我们主动调 tabs.remove，标记必须在
//     remove **之前**登记（onRemoved 是同步触发的，晚一步就来不及）
//   · window   —— removeInfo.isWindowClosing，Chrome 直接给的，白捡
//   · manual   —— 以上都不是，即 ⌘W / 点 ✕ / 中键
//
// 有两种关闭**天生记不到**，是 MV3 的硬约束不是缺陷：浏览器整体退出时 SW
// 跟着一起死，onRemoved 根本不跑（同 onUpdated 里 pinned:false 那段的处境）；
// 崩溃同理。所以列表里不会有「退出浏览器时开着的那些」。

const CLOSED_FLUSH_MS = 120;
const REASON_TTL_MS = 30_000;

/// tabId → {reason, at}：我们自己发起的关闭在这里登记原因。
const closeReasons = new Map();

function markClosing(tabIds, reason) {
  const at = Date.now();
  for (const id of tabIds) closeReasons.set(id, { reason, at });
}

/// 待上报的关闭记录。自动清理一次能关几百个标签 = 几百次 onRemoved，
/// 逐条发就是几百帧 WebSocket，合并成一条发。
let closedBuffer = [];
let closedFlushTimer = null;

async function recordClosed(tabId, removeInfo) {
  // SW 可能正是被这次 onRemoved 唤醒的，此时内存里的影子副本还是空的 ——
  // 真正的元信息在 storage.session 里（上一轮 pushMRU 存的，那份快照里
  // 这个标签还活着）。所以必须先 loadMRU 再读。
  await loadMRU();

  const meta = tabMeta[tabId];
  const marked = closeReasons.get(tabId);
  closeReasons.delete(tabId);

  // 影子副本里没有 = 这个标签从没进过任何一轮 pushMRU（后台打开且秒关）。
  // 没有 URL 的记录没有找回价值，直接丢，别往列表里塞空条目。
  if (!meta?.url) return;
  if (meta.incognito) return;                    // 无痕永不落盘
  if (!meta.url.startsWith("http")) return;      // chrome:// / 扩展页找回没意义

  const reason = marked?.reason ?? (removeInfo?.isWindowClosing ? "window" : "manual");

  // 用户自己关掉一个置顶标签（⌘W 两下、点 ✕、面板里的「关闭」）= 取消置顶（2026-10-03 用户定的：
  // 关掉就是不要了，收藏留着的话下次核对又把它开回来）。关窗口、浏览器退出不算 —— 那是会话
  // 结束，置顶要跟着会话恢复回来；自动清理从不碰置顶；unpin 原因的关闭是收藏已经没了。
  // 发在 forgetTab 之前：helper 按 tabId 的绑定认收藏，绑定要等它收到这条之后才随 MRU 推送解除。
  if (meta.pinned && (reason === "manual" || reason === "switcher")) {
    send({ type: "unpinned", host: hostOf(meta.url) ?? "", tabId, closed: true });
  }

  closedBuffer.push({
    url: meta.url,
    title: meta.title ?? "",
    favIconUrl: meta.favIconUrl ?? "",
    reason,
    closedAt: Date.now(),
  });

  clearTimeout(closedFlushTimer);
  closedFlushTimer = setTimeout(flushClosed, CLOSED_FLUSH_MS);
}

function flushClosed() {
  closedFlushTimer = null;

  // remove 抛错时登记的标记没人来取，攒着白占内存。tabId 在一次浏览器会话
  // 里不复用，所以陈旧标记不会误判成别的标签，纯粹是清理。
  const cutoff = Date.now() - REASON_TTL_MS;
  for (const [id, mark] of closeReasons) {
    if (mark.at < cutoff) closeReasons.delete(id);
  }

  if (closedBuffer.length === 0) return;
  const batch = closedBuffer;
  closedBuffer = [];
  // 断线时这批直接丢（send 自己会 return）：helper 不在没人接收，而等它
  // 回来时元信息早已不可查。和「没连着 helper 就不清理标签」同一个口径。
  send({ type: "tabsClosed", tabs: batch });
}

/// 从已关闭列表里找回一个标签。
async function reopenTab(url, active) {
  try {
    const tab = await chrome.tabs.create({ url, active: active !== false });
    // 用户是从状态栏点进来的，浏览器多半不在前台 —— 光 create 不会把窗口
    // 提到前面（和 activateTab 里那句同理）。
    if (active !== false && tab?.windowId !== undefined) {
      await chrome.windows.update(tab.windowId, { focused: true });
    }
  } catch (e) {
    send({ type: "log", message: `reopen failed (${url}): ${e}` });
  }
}

// ── ⌘Z 恢复刚关闭的标签（Arc 的做法） ──────────────────────────────────
//
// 按键由每个网页里的 undo-close.js 判（焦点不在输入框、网页没占用 ⌘Z），这里只管
// 恢复哪一个：Chrome 自己的最近关闭记录，和 ⇧⌘T 同一份 —— 带前进后退记录、回原窗口
// 原位置，最近关的是整个窗口就恢复窗口，连按往前。唯一的区别是跳过我们自动关掉的
//（存活时间清理、离线删掉的置顶）：不跳的话清理刚关了 47 个，⌘Z 恢复的是其中一个。
//
// Chrome 的记录里分不出谁关的，所以自动关之前先登一笔（网址 + 时间），挑的时候按
// 「同网址、时间对得上」认出来跳过。这份账放 storage.session：SW 回收不丢，浏览器
// 重启连同 Chrome 的最近关闭一起清空。

const UNDO_CLOSE_SETTING = "undoCloseTab";   // storage.local，helper 推来的开关
const AUTO_CLOSED_KEY = "autoClosed";        // storage.session，[{url, at}]
/// Chrome 记的关闭时间（秒）和我们登记的时间差在这之内算同一次关闭
const AUTO_CLOSED_MATCH_MS = 30_000;
const AUTO_CLOSED_KEEP_MS = 6 * 3600 * 1000;
const AUTO_CLOSED_LIMIT = 500;

/// 读改写要串行：清理和离线取消置顶可能前后脚登记，并发会互相覆盖
let autoClosedQueue = Promise.resolve();

/// 登记一批即将被我们自动关掉的标签。必须在 tabs.remove 之前 await 完。
function noteAutoClosed(tabs) {
  const urls = tabs.map((t) => t.url).filter((u) => typeof u === "string" && u);
  if (urls.length === 0) return Promise.resolve();
  autoClosedQueue = autoClosedQueue
    .then(async () => {
      const now = Date.now();
      const { [AUTO_CLOSED_KEY]: stored = [] } = await chrome.storage.session.get(AUTO_CLOSED_KEY);
      const kept = stored.filter((e) => now - e.at < AUTO_CLOSED_KEEP_MS);
      for (const url of urls) kept.push({ url, at: now });
      await chrome.storage.session.set({ [AUTO_CLOSED_KEY]: kept.slice(-AUTO_CLOSED_LIMIT) });
    })
    .catch((e) => send({ type: "log", message: `note auto-closed failed: ${e}` }));
  return autoClosedQueue;
}

/// 从 Chrome 的最近关闭记录（新的在前）里挑出 ⌘Z 该恢复的那条（标签或窗口），没有返回 null。
/// 登记过的一笔只抵一条记录：同一个网址可能被清理关过好几个。
function pickUndoTarget(recent, autoClosed) {
  const pending = autoClosed.slice();
  for (const entry of recent) {
    if (entry.tab) {
      const closedAt = (entry.lastModified ?? 0) * 1000;
      const i = pending.findIndex(
        (e) => e.url === entry.tab.url && Math.abs(e.at - closedAt) <= AUTO_CLOSED_MATCH_MS,
      );
      if (i !== -1) {
        pending.splice(i, 1);
        continue;
      }
      return entry.tab.sessionId ? entry : null;
    }
    if (entry.window) return entry.window.sessionId ? entry : null;
    // 别的类型（比如关掉的标签组）恢复不了：停在这里，不越过它去恢复更早的
    return null;
  }
  return null;
}

/// TabFlick 退出后 ⌘Z 回到浏览器原样（和「没连着 helper 就不清理标签」同一个口径）。
/// SW 刚被这次按键唤醒时 connected 还没回来，直接问持有连接的 offscreen 页。
async function helperConnected() {
  if (connected) return true;
  try {
    const state = await chrome.runtime.sendMessage({ target: "offscreen", type: "ws-state" });
    return state?.open === true;
  } catch {
    return false;
  }
}

async function undoCloseTab(senderTab) {
  if (!chrome.sessions || senderTab?.incognito) return;
  const { [UNDO_CLOSE_SETTING]: enabled } = await chrome.storage.local.get(UNDO_CLOSE_SETTING);
  if (enabled === false) return;   // 没收到过配置（老版 helper）按默认开
  if (!(await helperConnected())) return;

  const [recent, { [AUTO_CLOSED_KEY]: autoClosed = [] }] = await Promise.all([
    chrome.sessions.getRecentlyClosed(),
    chrome.storage.session.get(AUTO_CLOSED_KEY),
  ]);
  const target = pickUndoTarget(recent, autoClosed);
  // 两种结果都报给 helper 弹 toast：标签自己会出现，但「没东西可恢复」和「按了没反应」
  // 在屏幕上看起来一样
  if (!target) {
    reportToHelper({ type: "undoClosed", restored: false });
    return;
  }
  const restored = await chrome.sessions.restore((target.tab ?? target.window).sessionId);
  reportToHelper({ type: "undoClosed", restored: true, kind: target.window ? "window" : "tab", title: undoTitle(target) });
  reportRestoredPins(restored);
}

/// 恢复回来的固定标签报给 helper，把置顶记回来。自己关掉置顶标签时置顶记录当场删了
///（见 recordClosed），Chrome 恢复出来的标签却还是固定的 —— 不报的话两边对不上，要等下一次
/// 核对才收编回来，而且收编是按当前网址新建，原来的置顶地址就丢了。helper 那边认得出是刚关掉的
/// 那条（ClosedPinStash），原样放回；窗口里的置顶记录本来就没删，会认领原来那条，不会重复。
/// 恢复是 Chrome 直接建的标签，不经过 onUpdated(pinned:true)，所以只能在这里报。
function reportRestoredPins(restored) {
  const tabs = restored?.tab ? [restored.tab] : restored?.window?.tabs ?? [];
  for (const t of tabs) {
    const url = t?.url || t?.pendingUrl || "";
    if (t?.pinned && typeof t.id === "number" && url.startsWith("http")) {
      reportToHelper({ type: "pinnedTab", tabId: t.id, url, title: t.title ?? "", favIconUrl: t.favIconUrl ?? "" });
    }
  }
}

/// toast 上写的名字：标签取它的标题，窗口取它当时正在看的那个标签
function undoTitle(entry) {
  const tab = entry.tab ?? entry.window?.tabs?.find((t) => t.active) ?? entry.window?.tabs?.[0];
  return (tab?.title || tab?.url || "").slice(0, 200);
}

/// 不走 send：SW 刚被这次按键唤醒时 connected 可能还没回来，send 会直接丢掉。
/// 走到这里时 helperConnected 已经确认连着，offscreen 那边连接没开会自己丢。
function reportToHelper(obj) {
  chrome.runtime
    .sendMessage({ target: "offscreen", type: "ws-send", data: JSON.stringify(obj) })
    .catch(() => {});
}

/// 连按 ⌘Z 时一个一个来：并发的话几次都读到同一份记录，恢复的是同一条，只成功一次
let undoQueue = Promise.resolve();

function requestUndoClose(senderTab) {
  undoQueue = undoQueue
    .then(() => undoCloseTab(senderTab))
    .catch((e) => send({ type: "log", message: `undo close failed: ${e}` }));
}

/// 声明的网页脚本只在页面加载时注入，装扩展 / 更新扩展之前就开着的标签没有它 ——
/// 不补的话更新完得把网页刷新一遍才能用。休眠的标签跳过，它们被唤醒时会重新加载。
async function injectUndoClose() {
  if (!chrome.scripting) return;
  const tabs = await chrome.tabs.query({ url: ["http://*/*", "https://*/*"] });
  await Promise.all(
    tabs
      .filter((t) => !t.discarded && !t.incognito)
      .map((t) =>
        chrome.scripting
          .executeScript({ target: { tabId: t.id }, files: ["undo-close.js"] })
          .catch(() => {}),
      ),
  );
}

// ── 执行切换 ────────────────────────────────────────────────────────────

async function activateTab(tabId) {
  try {
    const tab = await chrome.tabs.get(tabId);
    await chrome.tabs.update(tabId, { active: true });
    // 目标可能在别的窗口 —— 光设 active 不会把那个窗口提到前面
    await chrome.windows.update(tab.windowId, { focused: true });
  } catch (e) {
    console.warn("[TabFlick] 切换失败，标签页可能已关闭:", tabId, e);
    await forgetTab(tabId);
  }
}

// ── 书签 ────────────────────────────────────────────────────────────────
//
// helper 侧的 ⌘E 搜索面板要能搜书签。整棵树摊平发过去（标题、网址、所在文件夹
// 路径），连接建立时发一次，之后任何增删改移都整份重发（合并 500ms）——增量
// 同步要维护两边一致性，几千条书签也就一两百 KB，不值得。helper 只放内存，
// 重连即重发，不落盘。

const BOOKMARKS_DEBOUNCE_MS = 500;
let bookmarksTimer = null;

async function pushBookmarks() {
  if (!connected || !chrome.bookmarks) return;
  let tree;
  try {
    tree = await chrome.bookmarks.getTree();
  } catch (e) {
    send({ type: "log", message: `bookmarks.getTree failed: ${e}` });
    return;
  }
  const items = [];
  const walk = (node, path) => {
    if (node.url) {
      // javascript: / chrome:// 这类打不开的不发
      if (node.url.startsWith("http")) items.push({ title: node.title ?? "", url: node.url, path });
      return;
    }
    // 根节点没有标题，它的孩子才是「书签栏 / 其他书签」这一层
    const next = node.title ? (path ? `${path} / ${node.title}` : node.title) : path;
    for (const child of node.children ?? []) walk(child, next);
  };
  for (const root of tree) walk(root, "");
  send({ type: "bookmarks", items });
}

function scheduleBookmarks() {
  clearTimeout(bookmarksTimer);
  bookmarksTimer = setTimeout(pushBookmarks, BOOKMARKS_DEBOUNCE_MS);
}

// 没有 bookmarks 权限时（老 manifest 没重载）这些事件不存在，跳过即可
if (chrome.bookmarks) {
  for (const name of ["onCreated", "onRemoved", "onChanged", "onMoved", "onImportEnded"]) {
    chrome.bookmarks[name]?.addListener(scheduleBookmarks);
  }
}

// ── WebSocket ───────────────────────────────────────────────────────────

function send(obj) {
  if (!connected) return;
  chrome.runtime
    .sendMessage({ target: "offscreen", type: "ws-send", data: JSON.stringify(obj) })
    .catch(() => {});
}

/// 确保 offscreen document 存在。它一旦创建就常驻，重复调用是安全的。
async function ensureOffscreen() {
  if (await chrome.offscreen.hasDocument()) return;
  try {
    await chrome.offscreen.createDocument({
      url: OFFSCREEN_PATH,
      // 没有哪个 reason 是为「保持 WebSocket」定义的，WORKERS 是最贴近的一项：
      // 我们确实需要一个独立于 service worker 生命周期的执行环境。
      reasons: ["WORKERS"],
      justification: "Maintain a persistent local WebSocket connection to the TabFlick helper.",
    });
  } catch (e) {
    // 并发调用时可能已经被另一次创建抢先，这不是错误
    if (!String(e).includes("Only a single offscreen")) {
      console.warn("[TabFlick] offscreen 创建失败:", e);
    }
  }
}

async function connect() {
  await ensureOffscreen();
  // 让 offscreen 汇报当前状态；没连上的话它会自己重连
  chrome.runtime
    .sendMessage({ target: "offscreen", type: "ws-poke" })
    .catch(() => {});
}

/// 处理 helper 发来的一条消息（由 offscreen 转发）。
async function handleHelperMessage(raw) {
  let msg;
  try {
    msg = JSON.parse(raw);
  } catch {
    return;   // 不是我们的协议，忽略
  }
  switch (msg.type) {
    case "switch":
      if (typeof msg.tabId === "number") await activateTab(msg.tabId);
      break;
    case "extensionFilesUpdated":
      if (typeof msg.version === "string") await reloadForUpdate(msg.version);
      break;
    case "unpin":
      // 取消收藏：撤销该域名下所有标签的置顶（收藏核对只补不撤，
      // 撤销必须由 helper 明确指令）
      if (Array.isArray(msg.hosts)) {
        const pinned = await chrome.tabs.query({ pinned: true });
        for (const t of pinned) {
          const h = hostOf(t.url ?? "");
          if (h && msg.hosts.includes(h)) {
            try {
              selfUnpinned.add(t.id);
              await chrome.tabs.update(t.id, { pinned: false });
            } catch (e) {
              selfUnpinned.delete(t.id);
              send({ type: "log", message: `unpin failed (${h}): ${e}` });
            }
          }
        }
      }
      break;
    case "closeDoubleClickedTab":
      // 第一下已选中标签。用浏览器的实时状态复核，过期的 MRU 不能关掉别的标签。
      try {
        const win = await chrome.windows.get(msg.windowId, { populate: true });
        const tab = win.tabs.find(t => t.active);
        if (win.focused && tab && tab.id === msg.tabId && tab.title === msg.title
            && tab.pinned === false) {
          await chrome.tabs.remove(tab.id);
        }
      } catch (e) {
        send({ type: "log", message: `closeDoubleClickedTab failed: ${e}` });
      }
      break;
    case "close":
      // 浮层卡片上的 ✕。关闭成功会触发 onRemoved → forgetTab → pushMRU，
      // 不用在这里重复维护 MRU。
      if (typeof msg.tabId === "number") {
        try {
          markClosing([msg.tabId], "switcher");
          await chrome.tabs.remove(msg.tabId);
        } catch (e) {
          // 标签可能已经没了（用户手动关掉的竞态），清掉本地记录即可
          send({ type: "log", message: `close failed: ${e}` });
          await forgetTab(msg.tabId);
        }
      }
      break;
    case "faviconQuery":
      // 书签 / 历史行的图标。取图必须在扩展页面里用 <img>（见 offscreen.js），
      // SW 里 fetch _favicon 拿到的永远是默认图。offscreen 页取完直接经 WS 回给 helper。
      if (Array.isArray(msg.items)) {
        await ensureOffscreen();
        chrome.runtime
          .sendMessage({ target: "offscreen", type: "favicon-query", items: msg.items })
          .catch((e) => send({ type: "log", message: `favicon-query → offscreen failed: ${e}` }));
      }
      break;
    case "historyQuery":
      // ⌘E 面板按输入实时查浏览器历史。让 Chrome 自己匹配（和地址栏一个口径），
      // 几万条也快；helper 只拿前几条。requestId 原样带回，helper 用它丢掉过期回包。
      // 空串 = 最近访问的（面板「历史记录」模式没输入时列这个）
      if (typeof msg.text === "string" && chrome.history) {
        try {
          const results = await chrome.history.search({
            text: msg.text,
            maxResults: msg.text.trim() ? 20 : 40,
            startTime: Date.now() - 90 * 24 * 3600 * 1000,
          });
          send({
            type: "history",
            requestId: msg.requestId,
            items: results
              .filter((r) => typeof r.url === "string" && r.url.startsWith("http"))
              .map((r) => ({ title: r.title ?? "", url: r.url, lastVisitTime: r.lastVisitTime ?? 0 })),
          });
        } catch (e) {
          send({ type: "log", message: `history.search failed: ${e}` });
        }
      }
      break;
    case "search":
      // ⌘E 面板里按 Tab 选「搜索」：用浏览器自己设的默认搜索引擎，新标签打开。
      // 走 chrome.search 而不是拼某家的网址 —— 引擎归浏览器管，我们不另设一份。
      if (typeof msg.text === "string" && msg.text.trim() && chrome.search) {
        try {
          await chrome.search.query({ text: msg.text, disposition: "NEW_TAB" });
        } catch (e) {
          send({ type: "log", message: `search failed: ${e}` });
        }
      }
      break;
    case "reload":
      // ⌘E 面板「操作」里的重新加载（不切过去，后台标签也能刷）
      if (typeof msg.tabId === "number") {
        try {
          await chrome.tabs.reload(msg.tabId);
        } catch (e) {
          send({ type: "log", message: `reload failed: ${e}` });
        }
      }
      break;
    case "navigate":
      // 「回到置顶地址」：置顶标签在地址栏里被导到别处后，回到收藏记的原始地址。
      // 只认 http(s)，别的协议（chrome:// / javascript:）一律不导
      if (typeof msg.tabId === "number" && typeof msg.url === "string" && /^https?:\/\//.test(msg.url)) {
        try {
          await chrome.tabs.update(msg.tabId, { url: msg.url });
        } catch (e) {
          send({ type: "log", message: `navigate failed: ${e}` });
        }
      }
      break;
    case "deleteHistory":
      // ⌘E 面板「操作」里的从历史记录中删除：删掉这个网址的全部访问记录
      //（chrome.history.deleteUrl 的语义，和地址栏里 ⇧⌦ 删建议是一回事）
      if (typeof msg.url === "string" && msg.url.startsWith("http") && chrome.history) {
        try {
          await chrome.history.deleteUrl({ url: msg.url });
        } catch (e) {
          send({ type: "log", message: `history.deleteUrl failed: ${e}` });
        }
      }
      break;
    case "reopen":
      // 从已关闭列表里找回一个标签
      if (typeof msg.url === "string" && msg.url.startsWith("http")) {
        await reopenTab(msg.url, msg.active);
      }
      break;
    case "ping":
      send({ type: "pong" });
      break;
    case "requestMRU":
      await pushMRU();
      break;
    case "settings":
      // app 推来的配置。范围过滤已移到 helper 侧，这里收下配置后推一份
      // 全量列表即可（helper 换了过滤条件后需要新数据立即生效）。
      if (typeof msg.scopeToWindow === "boolean") {
        settings.scopeToWindow = msg.scopeToWindow;
        pushMRU();
      }
      if (typeof msg.tabLifetimeHours === "number") {
        settings.tabLifetimeHours = msg.tabLifetimeHours;
      }
      // ⌘Z 的开关存 storage.local 而不是内存：按键常常正是把 SW 唤醒的那个事件，
      // 那时 helper 的配置还没重新推过来。不 await：写失败也别挡住下面的置顶核对
      if (typeof msg.undoCloseTab === "boolean") {
        chrome.storage.local
          .set({ [UNDO_CLOSE_SETTING]: msg.undoCloseTab })
          .catch((e) => send({ type: "log", message: `save undoCloseTab failed: ${e}` }));
      }
      // 必须先于 favorites 落位：ensureFavorites 会用到它
      if (Array.isArray(msg.pendingUnpinHosts)) {
        pendingUnpinHosts = msg.pendingUnpinHosts;
      }
      if (Array.isArray(msg.favorites)) {
        settings.favorites = msg.favorites;
        favoritesKnown = true;
        ensureFavorites();
      }
      break;
  }
}

// offscreen 转发上来的连接事件与数据。
// helper 的消息必须**串行**处理：发送顺序就是语义顺序（先 unpin 后推新
// 配置），async 处理器并发交错会把顺序打乱 —— 收编扫描在置顶撤掉之前
// 跑到，就会把刚取消的置顶又加回列表（取消置顶死循环，实测）。
let helperQueue = Promise.resolve();

// 这个 Profile 的固定身份：第一次随机生成，存 storage.local（每个 Profile 一份）。
// 每次 SW 启动都重写一次：helper 要在浏览器数据目录里按这串字认出它属于哪个 Profile
// 目录（读 Profile 名字用），重写保证它总在 LevelDB 的日志文件里、不被压缩掉。
let profileKeyPromise;
function profileKey() {
  profileKeyPromise ??= (async () => {
    const { profileKey: stored } = await chrome.storage.local.get("profileKey");
    const key = typeof stored === "string" && stored ? stored : crypto.randomUUID();
    await chrome.storage.local.set({ profileKey: key, profileKeySeenAt: Date.now() });
    return key;
  })().catch(() => null);
  return profileKeyPromise;
}

chrome.runtime.onMessage.addListener((message, sender) => {
  if (message?.target !== "sw") return;

  // 网页里的脚本（undo-close.js）只许发这一种。网页环境不可信，别让它走到下面
  // 转发 helper 消息的那些分支
  if (sender?.tab) {
    if (message.type === "undoCloseTab") requestUndoClose(sender.tab);
    return;
  }

  switch (message.type) {
    case "ws-open":
      if (!connected) {
        connected = true;
        console.log("[TabFlick] 已连接 helper");
        // 附带扩展版本：helper 核对 major.minor 配套，不一致会提示用户更新扩展
        // profileKey：这个 Profile 的固定身份（多 Profile 时每个 Profile 各一份扩展、
        // 各一条连接，连接 id 每次重连都变）。helper 按它给「最近关闭」分账、认 Profile 名字。
        profileKey().then((key) =>
          send({
            type: "requestSettings",
            extVersion: chrome.runtime.getManifest().version,
            profileKey: key,
            extensionId: chrome.runtime.id,
          }),
        );
        pushMRU();
        pushBookmarks();
        chrome.tabs
          .query({ active: true, lastFocusedWindow: true })
          .then(([tab]) => { if (tab) scheduleThumbnail(tab.id, tab.windowId); });
      }
      break;
    case "ws-close":
      connected = false;
      console.log("[TabFlick] 连接断开");
      break;
    case "ws-message":
      helperQueue = helperQueue
        .then(() => handleHelperMessage(message.data))
        .catch(() => {});
      break;
  }
});

// ── 事件挂载 ────────────────────────────────────────────────────────────

chrome.tabs.onActivated.addListener(({ tabId, windowId }) => {
  connect();          // 顺带做一次连接自愈
  touchTab(tabId);
  scheduleThumbnail(tabId, windowId);
});

// ⌘点击开到后台的标签排在当前标签后面（返回 promise 给测试等）
chrome.tabs.onCreated.addListener((tab) => noteBackgroundOpen(tab));

// 顺序是关键：recordClosed 要从影子副本里读元信息，而 forgetTab 会触发
// pushMRU 把这条从副本里清掉。两个都 async，不 await 串起来的话就是在赌
// 微任务的交错顺序。
chrome.tabs.onRemoved.addListener(async (tabId, removeInfo) => {
  await recordClosed(tabId, removeInfo);
  await forgetTab(tabId);
});

// 切换浏览器窗口时，那个窗口的当前标签页才是「最近使用」的
chrome.windows.onFocusChanged.addListener(async (windowId) => {
  if (windowId === chrome.windows.WINDOW_ID_NONE) return;
  // 多 Profile 时每个 Profile 各一条连接，helper 要知道前台是哪个 Profile 的窗口
  send({ type: "focused" });
  const [tab] = await chrome.tabs.query({ active: true, windowId });
  if (!tab) return;
  await touchTab(tab.id);
  scheduleThumbnail(tab.id, windowId);
});

// 标题 / favicon 变了要让 overlay 显示最新的。走节流版：这是全场最吵的事件。
chrome.tabs.onUpdated.addListener((tabId, changeInfo, tab) => {
  if (changeInfo.title || changeInfo.favIconUrl) schedulePush();
  // 置顶状态变化也要刷新推送 —— 切换器卡片的星标跟着它走
  if (changeInfo.pinned !== undefined) schedulePush();

  // 用户主动取消置顶（⌘W 关闭走的是 onRemoved，在 recordClosed 里另报）。
  // 是否命中收藏由 helper 判定（绑定优先、域名兜底）—— 收藏的事实源
  // 在 app，SW 重启后本地副本可能还是空的。我们自己发的 unpin 命令也会
  // 走到这里，但那时收藏已被移除，helper 查无此项、不会成环。
  //
  // ⚠️ 必须延迟核实：窗口/浏览器关闭的 teardown 也会给置顶标签发一次
  // pinned:false（实测：上报后 33ms 连接就断了，收藏被误删）。400ms 后
  // 标签还活着且仍未置顶，才算用户主动取消；标签没了就是关闭，忽略。
  // 浏览器整体退出时 SW 一起死，这个回调根本不会跑 —— 天然安全。
  // 用户置顶了一个标签 → 收编进收藏列表（置顶 = 收藏）。
  // 自家 ensure 补的置顶（selfPinned 标记）跳过，防环。
  if (changeInfo.pinned === true) {
    if (selfPinned.has(tabId)) {
      selfPinned.delete(tabId);
    } else if ((tab?.url ?? "").startsWith("http")) {
      send({ type: "pinnedTab", tabId, url: tab.url, title: tab?.title ?? "",
             favIconUrl: tab?.favIconUrl ?? "" });
    }
  }

  if (changeInfo.pinned === false) {
    if (selfUnpinned.has(tabId)) {
      // 自家 unpin 命令的回声，不当作用户动作
      selfUnpinned.delete(tabId);
      return;
    }
    const fallbackHost = hostOf(tab?.url ?? "") ?? "";
    setTimeout(async () => {
      try {
        const live = await chrome.tabs.get(tabId);
        if (!live.pinned) {
          send({ type: "unpinned", host: hostOf(live.url ?? "") ?? fallbackHost, tabId });
        }
      } catch {
        // 标签已不存在 —— 是关闭不是取消置顶
      }
    }, 400);
  }
});

// 标签页被拖到别的窗口 —— 按窗口过滤时列表内容会变。
// tabId 不变，所以 mru 里的历史position 自动跟着走，不用特殊处理。
chrome.tabs.onAttached.addListener(() => pushMRU());
chrome.tabs.onDetached.addListener(() => pushMRU());

// 工具栏图标点击 → 让 app 打开快捷搜索（⌥Space 那个面板）。
// app 那边关了搜索面板时会改开设置窗口。
chrome.action.onClicked.addListener(() => {
  connect();
  send({ type: "openSearch" });
});

function ensureAlarms() {
  chrome.alarms.create(RECONNECT_ALARM, { periodInMinutes: 0.5 });
  chrome.alarms.create(LIFETIME_ALARM, { periodInMinutes: LIFETIME_SWEEP_MINUTES });
}

chrome.runtime.onStartup.addListener(() => {
  startupSettleUntil = Date.now() + 2500;
  connect();
  ensureAlarms();
});
chrome.runtime.onInstalled.addListener((details) => {
  connect();
  ensureAlarms();
  // 浏览器自己升级也会触发 onInstalled，那次不用补（标签都是重新加载的）
  if (details?.reason === "install" || details?.reason === "update") {
    injectUndoClose().catch((e) => send({ type: "log", message: `inject undo-close failed: ${e}` }));
  }
});

// 兜底：helper 重启或连接意外断掉时，最多 30s 内恢复。
// 正常情况下连接由 helper 的定时 ping 维持，走不到这里。
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === RECONNECT_ALARM) connect();
  if (alarm.name === LIFETIME_ALARM) sweepExpiredTabs();
});

connect();
