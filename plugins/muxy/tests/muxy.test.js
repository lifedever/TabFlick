const assert = require("assert")
const { load, test, done, plain, fixture } = require("../../_shared/harness")
const dir = __dirname + "/.."
const reply = fixture(__dirname, "agents.json")
const SOCKET = "~/Library/Application Support/Muxy Dev/agents.sock"

;(async () => {
  await test("列表：照 Muxy 给的顺序，标题、位置、状态、当前，认不出的丢掉", async () => {
    const p = load(dir, { request: () => reply })
    const rows = plain(await p.handlers.list(""))
    assert.deepStrictEqual(rows.map((r) => r.title), ["切换器做得漂亮一些", "Deploy and retry the failed orders", "继续", "Review the migration"])
    assert.deepStrictEqual(rows.map((r) => r.detail), ["工作中", "等输入", "已完成", "空闲"])
    assert.deepStrictEqual(rows.map((r) => r.tone), ["secondary", "plain", "plain", "secondary"])
    assert.deepStrictEqual(rows.map((r) => r.badge), ["当前", undefined, undefined, undefined])
    assert.strictEqual(rows[1].subtitle, "quant-platform › fix-retry · Claude Code")
    assert.ok(rows.every((r) => r.actions[0].id === "open"))
    assert.ok(rows.every((r) => !r.icon), "不给 icon：TabFlick 画 Muxy 的 App 图标")
    assert.deepStrictEqual(p.appRequests, [{ socket: SOCKET, body: '{"verb":"agents.list"}' }])
  })

  await test("搜索：每个词都要出现在标题或位置里，不分大小写", async () => {
    const p = load(dir, { request: () => reply })
    assert.deepStrictEqual(plain(await p.handlers.list("quant RETRY")).map((r) => r.title), ["Deploy and retry the failed orders"])
    assert.deepStrictEqual(plain(await p.handlers.list("codex")).map((r) => r.title), ["继续"])
    assert.deepStrictEqual(plain(await p.handlers.list("切换器")).map((r) => r.title), ["切换器做得漂亮一些"])
    assert.deepStrictEqual(plain(await p.handlers.list("nothing-matches")), [])
    assert.deepStrictEqual(plain(await p.handlers.list("muxy codex")), [], "两个词分在两行时一行都不算")
  })

  await test("回车：用 Muxy 的会话链接打开（切到前台）", async () => {
    const p = load(dir, { request: () => reply })
    await p.handlers.list("")
    await p.handlers.perform("open", "0000000000000000000000000000000a:1038583615601724122")
    assert.deepStrictEqual(plain(p.appOpened), [{ url: "muxy-beta://session/1038583615601724122", activate: true }])
    assert.deepStrictEqual(p.toasts, [])
  })

  await test("运行环境卸掉后回车：再问一次 Muxy 找链接", async () => {
    const p = load(dir, { request: () => reply })
    await p.handlers.perform("open", "0000000000000000000000000000000a:1271527223715206859")
    assert.deepStrictEqual(plain(p.appOpened).map((o) => o.url), ["muxy-beta://session/1271527223715206859"])
    assert.strictEqual(p.appRequests.length, 1)
  })

  await test("没有链接、已经没了的 Agent：提示结束了，不乱开", async () => {
    const p = load(dir, { request: () => reply })
    await p.handlers.list("")
    await p.handlers.perform("open", "0000000000000000000000000000000b:42")
    await p.handlers.perform("open", "gone:1")
    assert.deepStrictEqual(p.appOpened, [])
    assert.deepStrictEqual(p.toasts, ["这个 Agent 已经结束了", "这个 Agent 已经结束了"])
  })

  await test("Muxy 没开：列表空着（显示空状态），菜单写一句，回车提示结束", async () => {
    const p = load(dir)
    assert.deepStrictEqual(plain(await p.handlers.list("")), [])
    assert.deepStrictEqual(plain(await p.handlers.menu()), [{ type: "note", text: "Muxy 没有开着" }])
    await p.handlers.perform("open", "0000000000000000000000000000000a:1")
    assert.deepStrictEqual(p.toasts, ["这个 Agent 已经结束了"])
  })

  await test("老版本 TabFlick 没有 appSocket：不去连，列表空着", async () => {
    const p = load(dir, { features: ["enter", "clock", "app"], request: () => reply })
    assert.deepStrictEqual(plain(await p.handlers.list("")), [])
    assert.deepStrictEqual(p.appRequests, [])
  })

  await test("Muxy 回错、回的不是 JSON：抛出去（TabFlick 留着上一次的行）", async () => {
    const failed = load(dir, { request: () => '{"ok":false,"error":"unknown command agents.list"}' })
    await assert.rejects(() => failed.handlers.list(""), /unknown command/)
    const garbled = load(dir, { request: () => "not json" })
    await assert.rejects(() => garbled.handlers.list(""))
    const busy = load(dir, { request: () => { throw "busy" } })
    await assert.rejects(() => busy.handlers.list(""))
  })

  await test("菜单：每个 Agent 一行，标题截短，点了跳过去", async () => {
    const p = load(dir, { request: () => reply })
    const rows = plain(await p.handlers.menu())
    assert.strictEqual(rows.length, 4)
    assert.strictEqual(rows[1].title, "Deploy and retry the failed orders")
    assert.strictEqual(rows[1].detail, "等输入")
    assert.strictEqual(rows[1].action, "open:0000000000000000000000000000000a:1038583615601724122")
    const long = load(dir, { request: () => JSON.stringify({ ok: true, value: { agents: [{ id: "a:1", title: "长".repeat(50), status: "idle", link: "muxy-beta://session/1" }] } }) })
    assert.strictEqual((await long.handlers.menu())[0].title.length, 36)
    await p.handlers.action(rows[1].action)
    assert.deepStrictEqual(plain(p.appOpened).map((o) => o.url), ["muxy-beta://session/1038583615601724122"])
  })

  await test("没有 Agent：菜单写一句", async () => {
    const p = load(dir, { request: () => '{"ok":true,"value":{"agents":[]}}' })
    assert.deepStrictEqual(plain(await p.handlers.menu()), [{ type: "note", text: "Muxy 里没有在跑的 Agent" }])
  })

  await test("英文界面", async () => {
    const p = load(dir, { locale: "en", request: () => reply })
    const rows = plain(await p.handlers.list(""))
    assert.deepStrictEqual(rows.map((r) => r.detail), ["Working", "Needs input", "Completed", "Idle"])
    assert.strictEqual(rows[0].badge, "Current")
    assert.strictEqual(rows[0].actions[0].title, "Switch to agent")
  })

  done()
})()
