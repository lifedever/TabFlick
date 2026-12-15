// 官方插件测试共用的沙箱：vm 里加载真实的 main.js，`tabflick` 用桩。不是插件（没有 manifest），不进商店。
//
//   const { load, test, done, plain } = require("../../_shared/harness")
//   const p = load(__dirname + "/..", { routes: (url) => ({ status: 200, text: "…" }) })
//   const rows = await p.handlers.list("")
const fs = require("fs")
const path = require("path")
const vm = require("vm")

/** 沙箱里建的对象原型和这边的不是同一个，deepStrictEqual 会连原型一起比 —— 先转成普通对象。 */
const plain = (x) => JSON.parse(JSON.stringify(x))

/**
 * 起一份插件。routes(url, options) 返回 {status, text}，抛错表示网络失败；不给就一律失败（本地插件不该联网）。
 * 返回沙箱（能直接调顶层函数）、注册的 handlers、发过的请求、打开过的网址、拷贝过的文字、toast、存储。
 */
// features：这个版本的 TabFlick 认哪些后来加的能力（同 JSPluginRuntime.features）；传 null 模拟没有这一项的老版本
// script(name)：App 插件的 tabflick.app.runScript 怎么回（返回输出、抛错）；不给 = 一律当没授权（"not permitted"）
// request(socket, body)：App 插件的 tabflick.app.request 怎么回（返回回包文本、抛错）；不给 = 一律当 App 没开（"not running"）
// disk：读本机文件的插件看到的文件，绝对路径 → {dir: true} 或 {text, modified}（毫秒）；home 是家目录（`~/` 按它展开）
// terminalName：tabflick.terminal.appName() 回什么；terminalFails：terminal.run 一律拒绝（模拟 TabFlick 拦下）
function load(dir, { locale = "zh", stored = {}, routes = null, settings = {},
  features = ["enter", "clock", "app", "appSocket", "files", "terminal", "time", "pluginIcon"],
  script = null, request = null, disk = {}, home = "/Users/test", terminalName = "终端", terminalFails = false } = {}) {
  const source = fs.readFileSync(path.join(dir, "main.js"), "utf8")
  const manifest = JSON.parse(fs.readFileSync(path.join(dir, "manifest.json"), "utf8"))
  const out = { requests: [], opened: [], copied: [], toasts: [], settingsOpened: 0, storage: { ...stored }, handlers: null,
    appOpened: [], scripts: [], appRequests: [], fileOps: [], terminal: [] }
  // 同 JSPluginRuntime.filesAPI：只有声明了 files 的插件有；路径要落在声明的目录里（这里不模拟符号链接）
  const expand = (p) => (String(p).startsWith("~/") ? home + String(p).slice(1) : String(p))
  const roots = (manifest.files || []).map(expand)
  const inside = (p) => roots.some((r) => p === r || p.startsWith(r + "/"))
  const files = manifest.files ? {
    list: async (raw) => {
      const p = expand(raw)
      out.fileOps.push({ op: "list", path: p })
      if (!p.startsWith("/") || !inside(p) || !disk[p]) throw "not found or not allowed"
      if (!disk[p].dir) throw "not a directory"
      return Object.keys(disk).filter((k) => k.startsWith(p + "/") && !k.slice(p.length + 1).includes("/")).sort().map((k) => ({
        name: k.slice(p.length + 1), path: k, dir: !!disk[k].dir,
        size: disk[k].dir ? 64 : Buffer.byteLength(disk[k].text), modified: disk[k].modified || 0,
      }))
    },
    read: async (raw, options) => {
      const p = expand(raw)
      out.fileOps.push({ op: "read", path: p, options: options ? { ...options } : undefined })
      if (!p.startsWith("/") || !inside(p) || !disk[p]) throw "not found or not allowed"
      if (disk[p].dir) throw "not a file"
      const bytes = Buffer.from(disk[p].text)
      const want = Math.min(Math.max(Number(options && options.bytes) || 65536, 1), 1 << 20)
      const fromEnd = options && options.from === "end"
      const offset = fromEnd ? Math.max(0, bytes.length - want) : 0
      return { text: bytes.subarray(offset, offset + want).toString("utf8"), size: bytes.length, modified: disk[p].modified || 0, offset }
    },
  } : undefined
  // 同 JSPluginRuntime.terminalAPI：只认 manifest 里写死的命令，参数要齐、要是声明过的、要是字符串（格式核对在 Swift 那边测）
  const build = (name, params) => {
    const spec = (manifest.terminal || {})[name]
    if (!spec || !params || typeof params !== "object") return null
    const declared = Object.keys(spec.params || {})
    const given = Object.keys(params)
    if (given.some((k) => !declared.includes(k)) || declared.some((k) => typeof params[k] !== "string")) return null
    const fill = (part) => (part.startsWith("{") ? params[part.slice(1, -1)] : part)
    const command = spec.command.map(fill).join(" ")
    return spec.directory ? "cd " + fill(spec.directory) + " && " + command : command
  }
  const terminal = manifest.terminal ? {
    run: async (name, params) => {
      if (terminalFails || build(name, params) === null) throw "blocked: no such command or bad params"
      out.terminal.push({ name, params: { ...params } })
      return true
    },
    command: (name, params) => build(name, params),
    appName: () => terminalName,
  } : undefined
  // 同 JSPluginRuntime.appAPI：只有声明了 app 的插件有；网址的 scheme 必须是声明过的，脚本必须是 manifest 里写死的
  const app = manifest.app ? {
    bundleId: manifest.app.bundleId,
    open: (url, options) => {
      const scheme = String(url).split(":")[0].toLowerCase()
      if (!(manifest.app.schemes || []).includes(scheme)) return false
      const activate = options && typeof options.activate === "boolean" ? options.activate : true
      out.appOpened.push({ url, activate })
      return true
    },
    runScript: async (name) => {
      if (!(manifest.app.scripts || {})[name]) throw new Error("blocked: no such script")
      out.scripts.push(name)
      if (!script) throw "not permitted"
      return script(name)
    },
    // 同 JSPluginRuntime.request：只认 manifest 里声明的 socket；对象按 JSON 发
    request: async (socket, body) => {
      if (!(manifest.app.sockets || []).includes(socket)) throw "blocked: not in app.sockets"
      const text = typeof body === "string" ? body : body && typeof body === "object" ? JSON.stringify(body) : null
      if (text === null) throw "bad request body"
      out.appRequests.push({ socket, body: text })
      if (!request) throw "not running"
      return request(socket, text)
    },
  } : undefined
  const sandbox = {
    tabflick: {
      locale,
      ...(features ? { features } : {}),
      register: (h) => { out.handlers = h },
      storage: {
        get: (k) => out.storage[k],
        set: (k, v) => { out.storage[k] = JSON.parse(JSON.stringify(v)); return true },
        remove: (k) => { delete out.storage[k] },
      },
      fetch: async (url, options) => {
        out.requests.push({ url, options })
        const host = new URL(url).host
        // 同 PluginNetPolicy：完全一样，或者落在 `*.example.com` 下面（不含它自己）
        const allowed = (manifest.hosts || []).some((h) => (h.startsWith("*.") ? host.endsWith(h.slice(1)) : h === host))
        if (!allowed) throw new Error("blocked: not in manifest hosts")
        if (!routes) throw new Error("network")
        return routes(url, options)
      },
      settings: { get: (k) => settings[k] },
      openURL: (url) => { out.opened.push(url); return true },
      openSettings: () => { out.settingsOpened++ },
      copy: (text) => { out.copied.push(text) },
      toast: (text, detail) => { out.toasts.push(detail ? text + " / " + detail : text) },
      ...(app ? { app } : {}),
      ...(files ? { files } : {}),
      ...(terminal ? { terminal } : {}),
    },
  }
  vm.createContext(sandbox)
  vm.runInContext(source, sandbox)
  out.sandbox = sandbox
  return out
}

let passed = 0
async function test(name, fn) {
  try { await fn(); passed++ } catch (e) { console.error("✗ " + name + "\n  " + e.message); process.exitCode = 1 }
}

function done() {
  console.log(process.exitCode ? "有失败" : `全部通过（${passed} 条）`)
}

const fixture = (dir, name) => fs.readFileSync(path.join(dir, "fixtures", name), "utf8")

module.exports = { load, test, done, plain, fixture }
