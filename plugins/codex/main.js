// 会话只在本机读取，打开链接只使用已核对的会话 UUID。
const ROOT = "~/.codex/sessions"
const LANG = (typeof tabflick !== "undefined" && tabflick.locale) || "en"

const DAY = 86400e3
/** 只列最近这么多天里动过的会话 */
const RECENT_DAYS = 30
const MAX_SESSIONS = 500
/** 两秒内再问直接用上次扫的：打字时每个键都会问一次 */
const RESCAN_MS = 2000
const MENU_COUNT = 10
/** 菜单里标题截到这么多字：右边那栏按最宽的标题对齐，太长会把整个子菜单撑宽 */
const MENU_TITLE = 36
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

const TEXT = {
  desktop: { zh: "在 ChatGPT 中打开", "zh-Hant": "在 ChatGPT 中開啟", en: "Open in ChatGPT", ja: "ChatGPT で開く", ko: "ChatGPT에서 열기", es: "Abrir en ChatGPT", fr: "Ouvrir dans ChatGPT", de: "In ChatGPT öffnen" },
  resume: { zh: "在 {0} 里继续", "zh-Hant": "在 {0} 中繼續", en: "Resume in {0}", ja: "{0} で再開", ko: "{0}에서 이어 가기", es: "Reanudar en {0}", fr: "Reprendre dans {0}", de: "In {0} fortsetzen" },
  copyCommand: { zh: "拷贝命令", "zh-Hant": "拷貝指令", en: "Copy Command", ja: "コマンドをコピー", ko: "명령 복사", es: "Copiar comando", fr: "Copier la commande", de: "Befehl kopieren" },
  copyDir: { zh: "拷贝目录路径", "zh-Hant": "拷貝資料夾路徑", en: "Copy Folder Path", ja: "フォルダのパスをコピー", ko: "폴더 경로 복사", es: "Copiar ruta de la carpeta", fr: "Copier le chemin du dossier", de: "Ordnerpfad kopieren" },
  copyID: { zh: "拷贝会话 ID", "zh-Hant": "拷貝工作階段 ID", en: "Copy Session ID", ja: "セッション ID をコピー", ko: "세션 ID 복사", es: "Copiar ID de sesión", fr: "Copier l’ID de session", de: "Sitzungs-ID kopieren" },
  copiedCommand: { zh: "已拷贝命令", "zh-Hant": "已拷貝指令", en: "Command copied", ja: "コマンドをコピーしました", ko: "명령을 복사함", es: "Comando copiado", fr: "Commande copiée", de: "Befehl kopiert" },
  copiedDir: { zh: "已拷贝目录路径", "zh-Hant": "已拷貝資料夾路徑", en: "Folder path copied", ja: "フォルダのパスをコピーしました", ko: "폴더 경로를 복사함", es: "Ruta copiada", fr: "Chemin copié", de: "Ordnerpfad kopiert" },
  copiedID: { zh: "已拷贝会话 ID", "zh-Hant": "已拷貝工作階段 ID", en: "Session ID copied", ja: "セッション ID をコピーしました", ko: "세션 ID를 복사함", es: "ID de sesión copiado", fr: "ID de session copié", de: "Sitzungs-ID kopiert" },
  missing: { zh: "找不到这个会话", "zh-Hant": "找不到這個工作階段", en: "Session not found", ja: "セッションが見つかりません", ko: "세션을 찾을 수 없음", es: "No se encontró la sesión", fr: "Session introuvable", de: "Sitzung nicht gefunden" },
  failed: { zh: "没能在终端里打开", "zh-Hant": "無法在終端機中打開", en: "Couldn't open in the terminal", ja: "ターミナルで開けませんでした", ko: "터미널에서 열 수 없음", es: "No se pudo abrir en el terminal", fr: "Impossible d’ouvrir dans le terminal", de: "Konnte nicht im Terminal geöffnet werden" },
  none: { zh: "最近 30 天没有 Codex 会话", "zh-Hant": "最近 30 天沒有 Codex 工作階段", en: "No Codex sessions in the last 30 days", ja: "過去 30 日間の Codex セッションはありません", ko: "최근 30일간 Codex 세션 없음", es: "No hay sesiones de Codex en los últimos 30 días", fr: "Aucune session Codex ces 30 derniers jours", de: "Keine Claude-Code-Sitzungen in den letzten 30 Tagen" },
  needsUpdate: { zh: "需要更新 TabFlick", "zh-Hant": "需要更新 TabFlick", en: "Update TabFlick to use this", ja: "TabFlick のアップデートが必要です", ko: "TabFlick 업데이트 필요", es: "Actualiza TabFlick para usarlo", fr: "Mettez à jour TabFlick", de: "TabFlick muss aktualisiert werden" },
  // 同 TabFlick 自己的「x 前」（各语言的译法照 scripts/l10n）
  justNow: { zh: "刚刚", "zh-Hant": "剛剛", en: "just now", ja: "数秒前", ko: "방금", es: "hace un momento", fr: "à l'instant", de: "gerade eben" },
  minutes: { zh: "{0} 分钟前", "zh-Hant": "{0} 分鐘前", en: "{0}m ago", ja: "{0}分前", ko: "{0}분 전", es: "hace {0} min", fr: "il y a {0} min", de: "vor {0} Min." },
  hours: { zh: "{0} 小时前", "zh-Hant": "{0} 小時前", en: "{0}h ago", ja: "{0}時間前", ko: "{0}시간 전", es: "hace {0} h", fr: "il y a {0} h", de: "vor {0} Std." },
  days: { zh: "{0} 天前", "zh-Hant": "{0} 天前", en: "{0}d ago", ja: "{0}日前", ko: "{0}일 전", es: "hace {0} d", fr: "il y a {0} j", de: "vor {0} Tg." },
}
function t(key, value) {
  const table = TEXT[key]
  const text = table[LANG] || table.en
  return value === undefined ? text : text.replace("{0}", String(value))
}

/** 这个版本的 TabFlick 有没有读文件、开终端（老版本没有 tabflick.files / terminal） */
function supported() {
  const features = tabflick.features || []
  return features.includes("files") && features.includes("terminal") && !!tabflick.app && !!tabflick.files && !!tabflick.terminal
}

function ago(ms) {
  const minutes = Math.floor(Math.max(0, Date.now() - ms) / 60000)
  if (minutes < 1) return t("justNow")
  if (minutes < 60) return t("minutes", minutes)
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return t("hours", hours)
  return t("days", Math.floor(hours / 24))
}

// Codex 把最近活跃的旧会话留在创建日期对应的目录里，按文件修改时间过滤。
let home = ""
let cache = new Map()
let lastScan, inflight
const INDEX = "~/.codex/session_index.jsonl"
const line = (s) => typeof s === "string" ? s.replace(/\s+/g, " ").trim().slice(0, 200) : ""

function parse(text) {
  try { return JSON.parse(text) } catch { return null } // 末行可能还在写
}

async function titles() {
  const names = new Map()
  let text
  try {
    text = (await tabflick.files.read(INDEX, { from: "end", bytes: 1 << 20 })).text
  } catch (error) {
    // CLI 没有给会话命名时可以没有索引。
    if (!String(error).includes("not found")) throw error
    return names
  }
  for (const raw of text.split("\n")) {
    const item = parse(raw)
    if (item && UUID.test(item.id) && line(item.thread_name)) names.set(item.id, line(item.thread_name))
  }
  return names
}

// 仅在索引缺标题时找用户的第一条消息，跳过开发指令和环境信息。
function firstPrompt(text) {
  for (const raw of text.split("\n")) {
    const entry = parse(raw)
    if (!entry || !entry.payload) continue
    const p = entry.payload
    if (entry.type === "event_msg" && p.type === "user_message" && line(p.message)) return line(p.message)
    if (entry.type !== "response_item" || p.type !== "message" || p.role !== "user" || !Array.isArray(p.content)) continue
    for (const part of p.content) {
      const value = line(part && part.text)
      if (value && !/^(# AGENTS\.md instructions|<environment_context>|<permissions instructions>|<INSTRUCTIONS>)/i.test(value)) return value
    }
  }
  return ""
}

async function inspect(file, names) {
  const old = cache.get(file.path)
  if (old && old.modified === file.modified && old.size === file.size) return old
  let head = await tabflick.files.read(file.path, { bytes: 32768 })
  if (!head.text.includes("\n") && head.size > 32768) head = await tabflick.files.read(file.path, { bytes: 1 << 20 })
  const meta = parse(head.text.split("\n", 1)[0])
  const p = meta && meta.type === "session_meta" && meta.payload
  const entry = { modified: file.modified, size: file.size }
  if (!p || typeof p.id !== "string" || !UUID.test(p.id) || typeof p.cwd !== "string" ||
      !p.cwd.startsWith("/") || /[\x00-\x1f\x7f]/.test(p.cwd) || typeof p.source === "object" ||
      ["exec", "subagent"].includes(p.source) || p.thread_source === "agent_created_thread") return entry
  let prompt = ""
  if (!names.has(p.id)) {
    prompt = firstPrompt(head.text)
    if (!prompt && head.size > 32768) prompt = firstPrompt((await tabflick.files.read(file.path, { bytes: 1 << 20 })).text)
  }
  return { ...entry, id: p.id, dir: p.cwd, branch: line(p.git && p.git.branch), prompt }
}

async function scan() {
  let years
  try {
    years = await tabflick.files.list(ROOT)
  } catch (error) {
    if (String(error).includes("not found")) return []
    throw error
  }
  const cutoff = Date.now() - RECENT_DAYS * DAY
  const files = []
  for (const year of years.filter(e => e.dir && /^\d{4}$/.test(e.name))) {
    const at = year.path.lastIndexOf("/.codex/sessions/")
    if (at > 0) home = year.path.slice(0, at)
    for (const month of await tabflick.files.list(year.path)) {
      if (!month.dir || !/^\d\d$/.test(month.name)) continue
      for (const day of await tabflick.files.list(month.path)) {
        if (!day.dir || !/^\d\d$/.test(day.name)) continue
        for (const f of await tabflick.files.list(day.path)) {
          if (!f.dir && f.modified >= cutoff && /^rollout-.*\.jsonl$/.test(f.name)) files.push(f)
        }
      }
    }
  }
  files.sort((a, b) => b.modified - a.modified)
  const names = await titles()
  const next = new Map(), seen = new Set(), results = []
  for (let i = 0; i < files.length && results.length < MAX_SESSIONS; i += 16) {
    const batch = files.slice(i, i + 16)
    const rows = await Promise.all(batch.map(async f => {
      try { return await inspect(f, names) } catch (error) {
        if (String(error).includes("not found")) return null // 扫描时归档
        throw error
      }
    }))
    rows.forEach((s, j) => {
      if (!s) return
      next.set(batch[j].path, s)
      if (!s.id || seen.has(s.id) || results.length >= MAX_SESSIONS) return
      seen.add(s.id)
      results.push({ ...s, title: names.get(s.id) || s.prompt || "Codex · " + s.id.slice(-8) })
    })
  }
  cache = next
  return results
}

async function sessions() {
  if (lastScan && Date.now() - lastScan.at < RESCAN_MS) return lastScan.sessions
  if (inflight) return inflight
  inflight = scan().then((list) => {
    lastScan = { at: Date.now(), sessions: list }
    inflight = null
    return list
  }, (e) => {
    inflight = null
    throw e
  })
  return inflight
}

async function find(id) {
  const key = String(id).toLowerCase()
  const list = await sessions()
  return list.find((s) => s.id.toLowerCase() === key) || null
}

// MARK: - 列表

function shortDir(dir) {
  return home && (dir === home || dir.startsWith(home + "/")) ? "~" + dir.slice(home.length) : dir
}

/** 目录拆成「项目名」（最后一段）和「所在位置」（上一级，家目录本身不写）：~/Documents/Dev/myb/quant-platform →
 *  quant-platform、~/Documents/Dev/myb；~/Downloads → Downloads、空；家目录本身 → ~、空 */
function place(dir) {
  const short = shortDir(dir)
  const cut = short.lastIndexOf("/")
  if (cut <= 0) return { name: short === "" ? "/" : short.replace(/^\//, "") || "/", location: "" }
  const location = short.slice(0, cut)
  return { name: short.slice(cut + 1), location: location === "~" ? "" : location }
}

/** 每个词都要出现在标题、目录或分支里（不分大小写） */
function matches(s, query) {
  const haystack = (s.title + " " + s.dir + " " + s.branch + " " + s.id).toLowerCase()
  return query.toLowerCase().split(/\s+/).filter(Boolean).every((word) => haystack.includes(word))
}

function row(s) {
  const features = tabflick.features || []
  const where = place(s.dir)
  return {
    id: s.id,
    title: s.title,
    // 项目名放最前：要找的是「哪个项目的会话」，完整路径太长、项目名总被截在最后
    subtitle: [where.name, s.branch, where.location].filter(Boolean).join(" · "),
    // 行首画 App 图标、行尾的「x 前」由 TabFlick 写（同面板里其他列表）；老版本不认这两样，退回灰色胶囊里的时间
    ...(features.includes("pluginIcon") ? { icon: { plugin: true } } : {}),
    ...(features.includes("time") ? { time: s.modified } : { detail: ago(s.modified), tone: "secondary" }),
    actions: [
      { id: "desktop", title: t("desktop"), symbol: "macwindow" },
      { id: "resume", title: t("resume", tabflick.terminal.appName()), symbol: "terminal.fill" },
      { id: "copy-command", title: t("copyCommand"), symbol: "doc.on.doc.fill" },
      { id: "copy-dir", title: t("copyDir"), symbol: "doc.on.doc.fill" },
      { id: "copy-id", title: t("copyID"), symbol: "doc.on.doc.fill" },
    ],
  }
}

async function resume(s) {
  try {
    await tabflick.terminal.run("resume", { dir: s.dir, id: s.id })
  } catch (e) {
    tabflick.toast(t("failed"))
  }
}

async function perform(action, id) {
  const s = await find(id)
  if (!s) {
    tabflick.toast(t("missing"))
    return
  }
  if (action === "desktop") {
    tabflick.app.open("codex://threads/" + s.id + "?hostId=local")
  } else if (action === "resume") {
    await resume(s)
  } else if (action === "copy-command") {
    const line = tabflick.terminal.command("resume", { dir: s.dir, id: s.id })
    if (!line) return tabflick.toast(t("failed"))
    tabflick.copy(line)
    tabflick.toast(t("copiedCommand"), line)
  } else if (action === "copy-dir") {
    tabflick.copy(s.dir)
    tabflick.toast(t("copiedDir"), s.dir)
  } else if (action === "copy-id") {
    tabflick.copy(s.id)
    tabflick.toast(t("copiedID"), s.id)
  }
}

tabflick.register({
  async list(query) {
    if (!supported()) return [{ id: "update", title: t("needsUpdate") }]
    const all = await sessions()
    return all.filter((s) => matches(s, query || "")).slice(0, 60).map(row)
  },

  async perform(actionID, rowID) {
    if (!supported()) return
    await perform(actionID, rowID)
  },

  async menu() {
    if (!supported()) return [{ type: "note", text: t("needsUpdate") }]
    const all = await sessions()
    if (!all.length) return [{ type: "note", text: t("none") }]
    // 最近的几个按项目分组（用户 2026-12-15 从示意图里选的）：项目之间按各自最近的那个排，组内按时间
    const groups = []
    for (const s of all.slice(0, MENU_COUNT)) {
      let group = groups.find((g) => g.dir === s.dir)
      if (!group) groups.push((group = { dir: s.dir, sessions: [] }))
      group.sessions.push(s)
    }
    const names = groups.map((g) => place(g.dir).name)
    const rows = []
    groups.forEach((group, i) => {
      // 两个项目同名（不同位置下的 app）：写成完整的 ~/… 分开
      const same = names.filter((n) => n === names[i]).length > 1
      rows.push({ type: "header", text: same ? shortDir(group.dir) : names[i] })
      for (const s of group.sessions) {
        rows.push({
          title: s.title.length > MENU_TITLE ? s.title.slice(0, MENU_TITLE - 1) + "…" : s.title,
          detail: ago(s.modified),
          tone: "secondary",
          action: "desktop:" + s.id,
        })
      }
    })
    return rows
  },

  async action(id) {
    if (supported() && String(id).startsWith("desktop:")) await perform("desktop", String(id).slice("desktop:".length))
  },
})
