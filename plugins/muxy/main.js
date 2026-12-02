// TabFlick 的 Muxy 插件（官方）。不联网：Agent 列表从 Muxy 的本机接口来（agents.sock，同它给命令行用的 app.sock 一个规矩），
// 跳过去用 Muxy 自己的会话链接（muxy-beta://session/…），打开时 Muxy 会切到前台并选中那个窗格。

const SOCKET = "~/Library/Application Support/Muxy Dev/agents.sock"
const LANG = (typeof tabflick !== "undefined" && tabflick.locale) || "en"

const TEXT = {
  blocked: { zh: "等输入", "zh-Hant": "等輸入", en: "Needs input", ja: "入力待ち", ko: "입력 대기", es: "Esperando respuesta", fr: "Attend une réponse", de: "Wartet auf Eingabe" },
  working: { zh: "工作中", "zh-Hant": "工作中", en: "Working", ja: "作業中", ko: "작업 중", es: "Trabajando", fr: "En cours", de: "Arbeitet" },
  completed: { zh: "已完成", "zh-Hant": "已完成", en: "Completed", ja: "完了", ko: "완료", es: "Completado", fr: "Terminé", de: "Abgeschlossen" },
  idle: { zh: "空闲", "zh-Hant": "閒置", en: "Idle", ja: "待機中", ko: "대기 중", es: "Inactivo", fr: "Inactif", de: "Inaktiv" },
  current: { zh: "当前", "zh-Hant": "目前", en: "Current", ja: "現在", ko: "현재", es: "Actual", fr: "Actif", de: "Aktuell" },
  open: { zh: "切换到 Agent", "zh-Hant": "切換到 Agent", en: "Switch to agent", ja: "エージェントに切り替え", ko: "에이전트로 전환", es: "Ir al agente", fr: "Aller à l’agent", de: "Zum Agenten wechseln" },
  ended: { zh: "这个 Agent 已经结束了", "zh-Hant": "這個 Agent 已經結束了", en: "This agent has ended", ja: "このエージェントは終了しました", ko: "이 에이전트는 종료되었습니다", es: "Este agente ha terminado", fr: "Cet agent est terminé", de: "Dieser Agent wurde beendet" },
  closed: { zh: "Muxy 没有开着", "zh-Hant": "Muxy 沒有開著", en: "Muxy isn't running", ja: "Muxy は起動していません", ko: "Muxy가 실행 중이 아님", es: "Muxy no está abierto", fr: "Muxy n’est pas ouvert", de: "Muxy ist nicht geöffnet" },
  none: { zh: "Muxy 里没有在跑的 Agent", "zh-Hant": "Muxy 裡沒有在執行的 Agent", en: "No agents running in Muxy", ja: "Muxy で動いているエージェントはありません", ko: "Muxy에서 실행 중인 에이전트 없음", es: "No hay agentes en ejecución en Muxy", fr: "Aucun agent en cours dans Muxy", de: "In Muxy laufen keine Agenten" },
}
function t(key) {
  const table = TEXT[key]
  return table[LANG] || table.en
}

const STATES = ["blocked", "working", "completed", "idle"]
/** 菜单里标题截到这么多字：右边那栏按最宽的标题对齐，太长会把整个子菜单撑宽 */
const MENU_TITLE = 36

/** Muxy 没开（socket 不在、连不上）。这时列表空着、菜单写一句，不当成出错（出错时 TabFlick 留着上一次的行，会跳到已经没了的 Agent） */
class MuxyClosed extends Error {}

/** 问 Muxy 要 Agent 列表（它给的顺序：最近用过的在前）。认不出的项丢掉。 */
async function agents() {
  if (!(tabflick.features || []).includes("appSocket")) throw new MuxyClosed()
  let text
  try {
    text = await tabflick.app.request(SOCKET, { verb: "agents.list" })
  } catch (e) {
    if (String(e) === "not running") throw new MuxyClosed()
    throw e
  }
  const reply = JSON.parse(text)
  if (!reply || reply.ok !== true || !reply.value || !Array.isArray(reply.value.agents)) {
    throw new Error("muxy: " + (reply && reply.error ? reply.error : "bad reply"))
  }
  return reply.value.agents.filter((a) => a && typeof a.id === "string" && a.id && typeof a.title === "string" && a.title)
}

function stateOf(agent) {
  return STATES.includes(agent.status) ? agent.status : "idle"
}

/** 每个词都要出现在标题或位置里（不分大小写）。 */
function matches(agent, query) {
  const haystack = (agent.title + " " + (agent.detail || "")).toLowerCase()
  return query.toLowerCase().split(/\s+/).filter(Boolean).every((word) => haystack.includes(word))
}

/** 最近一次列出来的：回车时按行 id 找回它的链接。闲置后运行环境会被卸掉，找不到就再问一次 Muxy。 */
let lastListed = new Map()

async function linkOf(id) {
  if (lastListed.has(id)) return lastListed.get(id)
  const found = (await agents()).find((a) => a.id === id)
  return found ? found.link : null
}

async function open(id) {
  let link = null
  try {
    link = await linkOf(id)
  } catch (e) {
    if (!(e instanceof MuxyClosed)) throw e
  }
  if (!link || !tabflick.app.open(link)) tabflick.toast(t("ended"))
}

tabflick.register({
  async list(query) {
    let all
    try {
      all = await agents()
    } catch (e) {
      if (e instanceof MuxyClosed) return []
      throw e
    }
    lastListed = new Map(all.map((a) => [a.id, typeof a.link === "string" ? a.link : null]))
    return all.filter((a) => matches(a, query || "")).map((a) => {
      const state = stateOf(a)
      return {
        id: a.id,
        title: a.title,
        badge: a.current ? t("current") : undefined,
        subtitle: a.detail || undefined,
        detail: t(state),
        // 等你处理的两种（等输入、做完了没看）用正文颜色，工作中、空闲用灰色
        tone: state === "blocked" || state === "completed" ? "plain" : "secondary",
        actions: [{ id: "open", title: t("open"), symbol: "arrow.right.circle" }],
      }
    })
  },

  async perform(actionID, rowID) {
    if (actionID === "open") await open(rowID)
  },

  async menu() {
    let all
    try {
      all = await agents()
    } catch (e) {
      if (e instanceof MuxyClosed) return [{ type: "note", text: t("closed") }]
      throw e
    }
    if (!all.length) return [{ type: "note", text: t("none") }]
    return all.map((a) => ({
      title: a.title.length > MENU_TITLE ? a.title.slice(0, MENU_TITLE - 1) + "…" : a.title,
      detail: t(stateOf(a)),
      tone: "secondary",
      action: "open:" + a.id,
    }))
  },

  async action(id) {
    if (String(id).startsWith("open:")) await open(String(id).slice("open:".length))
  },
})
