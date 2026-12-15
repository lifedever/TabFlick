// TabFlick 的 Claude Code 插件（官方）。不联网：会话从本机 ~/.claude/projects 读（只读，每个会话文件只读结尾一段），
// 回车用设置里选的终端在会话的目录里执行 `claude --resume <会话 ID>`（命令写死在 manifest 的 terminal 里，这里只填参数）。
//
// 会话文件是一行一个 JSON 的 jsonl，动辄几 MB 到上百 MB，不能整个读。要的几样都在结尾附近（2026-12-15 本机 200 个会话实测，
// 都在结尾 33 KB 以内）：每轮对话后都会写一行 ai-title（自动标题）和 last-prompt（最后发的话），custom-title 是用户起的名字，
// 用户和 Claude 的每条消息都带 cwd、gitBranch。最后几行是很长的工具输出时，结尾 64 KB 里可能没有一行完整的，再多读一些。
//
// 回到哪个目录：`claude --resume` 要在会话所属的项目目录里执行，项目目录名是 cwd 把字母数字以外的字符都换成 `-`。
// 会话中途 cwd 可能变过，所以挑一个换算后和项目目录名对得上的 cwd，结尾里没有就去开头找。

const ROOT = "~/.claude/projects"
const LANG = (typeof tabflick !== "undefined" && tabflick.locale) || "en"

const DAY = 86400e3
/** 只列最近这么多天里动过的会话 */
const RECENT_DAYS = 30
/** 最多读这么多个会话（按最近动过的排）。列表最多画 60 行，其余给搜索用：30 天里的都要搜得到
 *  （本机 2026-12-15：30 天 307 个，原来卡 200 漏掉两三周前那批），500 是防极端情况的封顶 */
const MAX_SESSIONS = 500
const TAIL = 64 * 1024
const TAIL_MAX = 1024 * 1024
const HEAD = 64 * 1024
/** 两秒内再问直接用上次扫的：打字时每个键都会问一次 */
const RESCAN_MS = 2000
const MENU_COUNT = 10
/** 菜单里标题截到这么多字：右边那栏按最宽的标题对齐，太长会把整个子菜单撑宽 */
const MENU_TITLE = 36
/** 一行超过这么长就不整行 JSON.parse（标题那几种行都很短，长的是工具输出） */
const SMALL_LINE = 100 * 1024
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

const TEXT = {
  resume: { zh: "在 {0} 里继续", "zh-Hant": "在 {0} 中繼續", en: "Resume in {0}", ja: "{0} で再開", ko: "{0}에서 이어 가기", es: "Reanudar en {0}", fr: "Reprendre dans {0}", de: "In {0} fortsetzen" },
  copyCommand: { zh: "拷贝命令", "zh-Hant": "拷貝指令", en: "Copy Command", ja: "コマンドをコピー", ko: "명령 복사", es: "Copiar comando", fr: "Copier la commande", de: "Befehl kopieren" },
  copyDir: { zh: "拷贝目录路径", "zh-Hant": "拷貝資料夾路徑", en: "Copy Folder Path", ja: "フォルダのパスをコピー", ko: "폴더 경로 복사", es: "Copiar ruta de la carpeta", fr: "Copier le chemin du dossier", de: "Ordnerpfad kopieren" },
  copyID: { zh: "拷贝会话 ID", "zh-Hant": "拷貝工作階段 ID", en: "Copy Session ID", ja: "セッション ID をコピー", ko: "세션 ID 복사", es: "Copiar ID de sesión", fr: "Copier l’ID de session", de: "Sitzungs-ID kopieren" },
  copiedCommand: { zh: "已拷贝命令", "zh-Hant": "已拷貝指令", en: "Command copied", ja: "コマンドをコピーしました", ko: "명령을 복사함", es: "Comando copiado", fr: "Commande copiée", de: "Befehl kopiert" },
  copiedDir: { zh: "已拷贝目录路径", "zh-Hant": "已拷貝資料夾路徑", en: "Folder path copied", ja: "フォルダのパスをコピーしました", ko: "폴더 경로를 복사함", es: "Ruta copiada", fr: "Chemin copié", de: "Ordnerpfad kopiert" },
  copiedID: { zh: "已拷贝会话 ID", "zh-Hant": "已拷貝工作階段 ID", en: "Session ID copied", ja: "セッション ID をコピーしました", ko: "세션 ID를 복사함", es: "ID de sesión copiado", fr: "ID de session copié", de: "Sitzungs-ID kopiert" },
  missing: { zh: "找不到这个会话", "zh-Hant": "找不到這個工作階段", en: "Session not found", ja: "セッションが見つかりません", ko: "세션을 찾을 수 없음", es: "No se encontró la sesión", fr: "Session introuvable", de: "Sitzung nicht gefunden" },
  failed: { zh: "没能在终端里打开", "zh-Hant": "無法在終端機中打開", en: "Couldn't open in the terminal", ja: "ターミナルで開けませんでした", ko: "터미널에서 열 수 없음", es: "No se pudo abrir en el terminal", fr: "Impossible d’ouvrir dans le terminal", de: "Konnte nicht im Terminal geöffnet werden" },
  none: { zh: "最近 30 天没有 Claude Code 会话", "zh-Hant": "最近 30 天沒有 Claude Code 工作階段", en: "No Claude Code sessions in the last 30 days", ja: "過去 30 日間の Claude Code セッションはありません", ko: "최근 30일간 Claude Code 세션 없음", es: "No hay sesiones de Claude Code en los últimos 30 días", fr: "Aucune session Claude Code ces 30 derniers jours", de: "Keine Claude-Code-Sitzungen in den letzten 30 Tagen" },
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
  return features.includes("files") && features.includes("terminal") && !!tabflick.files && !!tabflick.terminal
}

function ago(ms) {
  const minutes = Math.floor(Math.max(0, Date.now() - ms) / 60000)
  if (minutes < 1) return t("justNow")
  if (minutes < 60) return t("minutes", minutes)
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return t("hours", hours)
  return t("days", Math.floor(hours / 24))
}

// MARK: - 读会话文件

/** Claude Code 的项目目录名：cwd 里字母数字以外的字符都换成 `-`（和它自己的写法一样按 UTF-16 逐个换） */
function encode(path) {
  return path.replace(/[^a-zA-Z0-9]/g, "-")
}

/** 一行里第一个 `"key":"…"` 的值（解开 JSON 转义）。顶层字段写在消息内容前面，取第一个就是顶层的那个；
 *  消息内容里出现的同名键在字符串里，引号是转义过的，对不上 `"key":"` 这个样子。 */
function field(line, key) {
  const marker = '"' + key + '":"'
  const at = line.indexOf(marker)
  if (at < 0) return undefined
  const start = at + marker.length
  let end = start
  while (end < line.length) {
    const c = line.charCodeAt(end)
    if (c === 92) { end += 2; continue }
    if (c === 34) break
    end++
  }
  if (end >= line.length) return undefined
  try {
    return JSON.parse('"' + line.slice(start, end) + '"')
  } catch (e) {
    return undefined
  }
}

/** 短行整行解析取一个字符串字段 */
function small(line, key) {
  if (line.length > SMALL_LINE) return undefined
  try {
    const value = JSON.parse(line)[key]
    return typeof value === "string" ? value : undefined
  } catch (e) {
    return undefined
  }
}

/**
 * 从一段文字里从后往前找：用户起的名字、自动标题、最后发的话、接续到哪个会话、出现过的 cwd（新的在前）、最近的分支。
 * cutHead / cutTail：第一行 / 最后一行可能是读到一半的，丢掉。
 */
function scanLines(text, cutHead, cutTail) {
  const lines = text.split("\n")
  if (cutHead) lines.shift()
  if (cutTail) lines.pop()
  const out = { cwds: [] }
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i]
    if (line.length < 2) continue
    if (out.customTitle === undefined && line.includes('"type":"custom-title"')) out.customTitle = small(line, "customTitle")
    else if (out.aiTitle === undefined && line.includes('"type":"ai-title"')) out.aiTitle = small(line, "aiTitle")
    else if (out.lastPrompt === undefined && line.includes('"type":"last-prompt"')) out.lastPrompt = small(line, "lastPrompt")
    else if (out.continuedIn === undefined && line.includes('"type":"continued-in"')) out.continuedIn = small(line, "continuedInSessionId")
    if (line.includes('"cwd":"')) {
      const cwd = field(line, "cwd")
      if (cwd && cwd.startsWith("/") && !out.cwds.includes(cwd) && out.cwds.length < 8) out.cwds.push(cwd)
      if (out.branch === undefined) out.branch = field(line, "gitBranch")
    }
  }
  return out
}

/** 压成一行、截到 200 字（最后发的话可能是贴进去的一大段，存进插件存储也要省着） */
function oneLine(text) {
  return typeof text === "string" ? text.replace(/\s+/g, " ").trim().slice(0, 200) : ""
}

/** 读一个会话文件，整理成列表要的样子。不列的是 null：没有能回去的目录（一个 cwd 都没有），或者一个标题都没有
 *  （只执行过斜杠命令、没真正说过话的会话，last-prompt 行不带文字；Claude Code 自己的 /resume 也不列它们）。 */
async function inspect(file) {
  let tail = await tabflick.files.read(file.path, { from: "end", bytes: TAIL })
  let found = scanLines(tail.text, tail.offset > 0, false)
  const titled = (f) => f.customTitle || f.aiTitle || f.lastPrompt
  if (tail.offset > 0 && (!found.cwds.length || !titled(found))) {
    tail = await tabflick.files.read(file.path, { from: "end", bytes: TAIL_MAX })
    found = scanLines(tail.text, tail.offset > 0, false)
  }
  let dir = found.cwds.find((cwd) => encode(cwd) === file.project)
  if (!dir && tail.offset > 0) {
    const head = await tabflick.files.read(file.path, { from: "start", bytes: HEAD })
    const early = scanLines(head.text, false, head.size > HEAD)
    dir = early.cwds.slice().reverse().find((cwd) => encode(cwd) === file.project)
    if (!found.cwds.length) found.cwds = early.cwds.slice().reverse()
  }
  dir = dir || found.cwds[0]
  const title = oneLine(found.customTitle) || oneLine(found.aiTitle) || oneLine(found.lastPrompt)
  if (!dir || !title) return null
  return {
    id: file.id, path: file.path, project: file.project, size: file.size, modified: file.modified, dir, title,
    // HEAD = 分离头指针、或者不在哪个分支上，写出来没有意义
    branch: found.branch && found.branch !== "HEAD" ? found.branch : "", continuedIn: found.continuedIn || "",
  }
}

// MARK: - 扫描 + 缓存

/** 会话文件路径 → 读出来的东西；大小和修改时间都没变就不重读。存在插件存储里，闲置卸掉再加载也不用全读一遍 */
let cache = null
let lastScan = null
let inflight = null
/** 家目录（列表里显示成 ~）：从 ~/.claude/projects 列出来的真实路径里取 */
let home = ""

function loadCache() {
  if (cache) return
  cache = new Map()
  const stored = tabflick.storage.get("sessions")
  if (!Array.isArray(stored)) return
  for (const s of stored) {
    if (s && typeof s.path === "string" && typeof s.id === "string" && typeof s.dir === "string") cache.set(s.path, s)
  }
}

async function scan() {
  loadCache()
  let projects
  try {
    projects = (await tabflick.files.list(ROOT)).filter((e) => e.dir)
  } catch (e) {
    return []   // 没装过 Claude Code（没有这个目录）
  }
  // ~/.claude 是链到别处的符号链接时列出来的是真实路径，认不出家目录就不缩写
  const at = projects.length ? projects[0].path.lastIndexOf("/.claude/projects/") : -1
  home = at > 0 ? projects[0].path.slice(0, at) : ""
  const cutoff = Date.now() - RECENT_DAYS * DAY
  const lists = await Promise.all(projects.map((p) => tabflick.files.list(p.path).then(
    (entries) => entries
      .filter((e) => !e.dir && e.name.endsWith(".jsonl") && UUID.test(e.name.slice(0, -6)) && e.modified >= cutoff)
      .map((e) => ({ id: e.name.slice(0, -6).toLowerCase(), path: e.path, project: p.name, size: e.size, modified: e.modified })),
    () => [])))
  const files = lists.flat().sort((a, b) => b.modified - a.modified).slice(0, MAX_SESSIONS)
  let changed = files.length !== cache.size
  const read = await Promise.all(files.map(async (f) => {
    const cached = cache.get(f.path)
    if (cached && cached.size === f.size && cached.modified === f.modified) return cached
    changed = true
    let found = null
    try {
      found = await inspect(f)
    } catch (e) {
      // 读的途中被删了、改了：下次再试（不进缓存）
      return null
    }
    // 不列的（没有目录、没有标题）也记下来：不记的话每次扫描都要重读一遍
    return found || { id: f.id, path: f.path, project: f.project, size: f.size, modified: f.modified, dir: "", skip: true }
  }))
  const entries = read.filter(Boolean)
  if (changed) {
    cache = new Map(entries.map((s) => [s.path, s]))
    tabflick.storage.set("sessions", entries)
  }
  const sessions = []
  const seen = new Set()
  for (const s of entries) {
    if (s.skip || seen.has(s.id)) continue
    seen.add(s.id)
    sessions.push(s)
  }
  // 接续到新会话的旧会话不列（新的那个在列表里时）
  return sessions.filter((s) => !(s.continuedIn && seen.has(s.continuedIn)))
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
  return list.find((s) => s.id === key) || null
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
  const haystack = (s.title + " " + s.dir + " " + s.branch).toLowerCase()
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
    // 行首画 Claude logo、行尾的「x 前」由 TabFlick 写（同面板里其他列表）；老版本不认这两样，退回灰色胶囊里的时间
    ...(features.includes("pluginIcon") ? { icon: { plugin: true } } : {}),
    ...(features.includes("time") ? { time: s.modified } : { detail: ago(s.modified), tone: "secondary" }),
    actions: [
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
  if (action === "resume") {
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
          action: "resume:" + s.id,
        })
      }
    })
    return rows
  },

  async action(id) {
    if (supported() && String(id).startsWith("resume:")) await perform("resume", String(id).slice("resume:".length))
  },
})
