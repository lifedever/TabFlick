// Claude Code 插件的测试：假的 ~/.claude/projects（照真实会话文件的行结构手写，不放真实对话内容）。
//   node plugins/claude-code/tests/claude-code.test.js
const assert = require("assert")
const { load, test, done, plain } = require("../../_shared/harness")
const dir = __dirname + "/.."

const HOME = "/Users/test"
const ROOT = HOME + "/.claude/projects"
const now = Date.now()
const MIN = 60e3
const DAY = 86400e3

// 会话文件里几种行的样子（字段顺序照真实文件：消息行 cwd、gitBranch 在 message 前面；标题类的短行 type 在最前）
const user = (cwd, branch, text) => JSON.stringify({ parentUuid: null, isSidechain: false, userType: "external", cwd, sessionId: "x",
  version: "2.1.0", gitBranch: branch, type: "user", message: { role: "user", content: text }, uuid: "u" })
const assistant = (cwd, branch, text) => JSON.stringify({ parentUuid: "u", isSidechain: false, userType: "external", cwd, sessionId: "x",
  version: "2.1.0", gitBranch: branch, type: "assistant", message: { role: "assistant", content: [{ type: "text", text }] }, uuid: "a" })
const aiTitle = (title) => JSON.stringify({ type: "ai-title", aiTitle: title, sessionId: "x" })
const customTitle = (title) => JSON.stringify({ type: "custom-title", customTitle: title, sessionId: "x" })
const lastPrompt = (text) => JSON.stringify({ type: "last-prompt", lastPrompt: text, leafUuid: "l", sessionId: "x" })
const continuedIn = (id) => JSON.stringify({ type: "continued-in", sessionId: "x", continuedInSessionId: id, timestamp: "2026-12-01T00:00:00Z" })
const attachment = (size) => JSON.stringify({ type: "attachment", content: "x".repeat(size) })
const jsonl = (...lines) => lines.join("\n") + "\n"

const ID = {
  app: "11111111-1111-4111-8111-111111111111",
  older: "22222222-2222-4222-8222-222222222222",
  renamed: "33333333-3333-4333-8333-333333333333",
  replaced: "44444444-4444-4444-8444-444444444444",
  stale: "55555555-5555-4555-8555-555555555555",
  moved: "66666666-6666-4666-8666-666666666666",
  bigTail: "77777777-7777-4777-8777-777777777777",
  empty: "88888888-8888-4888-8888-888888888888",
  command: "99999999-9999-4999-8999-999999999999",
  detached: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
}
const APP = "/Users/test/Dev/app"
const CN = "/Users/test/文档/笔记"
// 项目目录名：字母数字以外的字符（中文、/）都换成 -
const CN_PROJECT = "-Users-test------"

function disk() {
  const d = {
    [HOME + "/.claude"]: { dir: true },
    [ROOT]: { dir: true },
    [ROOT + "/-Users-test-Dev-app"]: { dir: true },
    [ROOT + "/-Users-test-Dev-app/memory"]: { dir: true },
    [ROOT + "/" + CN_PROJECT]: { dir: true },
  }
  const put = (project, id, text, modified) => { d[`${ROOT}/${project}/${id}.jsonl`] = { text, modified } }
  // 最近的：自动标题 + 最后一句，标题取自动标题；分支取最近那条消息的
  put("-Users-test-Dev-app", ID.app, jsonl(user(APP, "dev", "第一句"), lastPrompt("先看看"), aiTitle("旧标题"), assistant(APP, "main", "好"),
    lastPrompt("把切换器做得漂亮一些"), aiTitle("切换器改版")), now - 2 * MIN)
  // 只有最后一句（老版本没有 ai-title）
  put("-Users-test-Dev-app", ID.older, jsonl(user(APP, "main", "修一下\n更新检查"), lastPrompt("修一下\n  更新检查")), now - 3 * 60 * MIN)
  // 用户起了名字：压过自动标题
  put("-Users-test-Dev-app", ID.renamed, jsonl(user(APP, "", "x"), aiTitle("自动起的"), customTitle("发版清单")), now - 2 * DAY)
  // 接续到了 app 那个会话：不列
  put("-Users-test-Dev-app", ID.replaced, jsonl(user(APP, "main", "x"), lastPrompt("旧的"), continuedIn(ID.app)), now - 5 * DAY)
  // 31 天前：不列
  put("-Users-test-Dev-app", ID.stale, jsonl(user(APP, "main", "x"), lastPrompt("很久以前")), now - 31 * DAY)
  // 不是会话 ID 的文件、目录：不列
  d[`${ROOT}/-Users-test-Dev-app/notes.jsonl`] = { text: jsonl(user(APP, "main", "x"), lastPrompt("不是会话")), modified: now }
  // 中途 cd 到了别处：结尾的 cwd 对不上项目目录名，回开头找对得上的那个
  put(CN_PROJECT, ID.moved, jsonl(user(CN, "main", "开头"), attachment(70 * 1024), user("/Users/test/别处", "feature", "后来"),
    lastPrompt("整理笔记")), now - 10 * MIN)
  // 结尾是一行很长的工具输出：结尾 64 KB 里没有一整行，多读一些
  put("-Users-test-Dev-app", ID.bigTail, jsonl(user(APP, "main", "x"), lastPrompt("长输出之前"), aiTitle("跑测试"), attachment(80 * 1024)),
    now - 20 * MIN)
  // 一个 cwd 都没有（只开了没说话）：不列
  put("-Users-test-Dev-app", ID.empty, jsonl(JSON.stringify({ type: "permission-mode", mode: "default" })), now - MIN)
  // 只执行过斜杠命令：有 cwd，last-prompt 行不带文字，一个标题都没有：不列
  put("-Users-test-Dev-app", ID.command, jsonl(user(APP, "main", "<command-name>/model</command-name>"),
    JSON.stringify({ type: "last-prompt", leafUuid: "l", sessionId: "x" })), now - 30 * 1000)
  // 不在分支上（HEAD）：分支不写
  put("-Users-test-Dev-app", ID.detached, jsonl(user("/Users/test/Dev/app", "HEAD", "x"), lastPrompt("看看日志")), now - 4 * DAY)
  return d
}

;(async () => {
  await test("列表：最近 30 天、按最近动过的排；第二行「项目 · 分支 · 所在位置」，行首插件图标，行尾时间交给 TabFlick", async () => {
    const p = load(dir, { disk: disk(), home: HOME, terminalName: "iTerm" })
    const rows = plain(await p.handlers.list(""))
    assert.deepStrictEqual(rows.map((r) => r.id), [ID.app, ID.moved, ID.bigTail, ID.older, ID.renamed, ID.detached])
    assert.deepStrictEqual(rows.map((r) => r.title), ["切换器改版", "整理笔记", "跑测试", "修一下 更新检查", "发版清单", "看看日志"])
    assert.deepStrictEqual(rows.map((r) => r.subtitle),
      ["app · main · ~/Dev", "笔记 · feature · ~/文档", "app · main · ~/Dev", "app · main · ~/Dev", "app · ~/Dev", "app · ~/Dev"])
    assert.ok(rows.every((r) => r.detail === undefined), "时间给 time，不再放灰色胶囊")
    assert.strictEqual(rows[0].time, now - 2 * MIN, "time 是会话文件的修改时间（毫秒）")
    assert.ok(rows.every((r) => r.icon && r.icon.plugin === true), "行首画插件自己的图标（Claude logo）")
    assert.deepStrictEqual(rows[0].actions.map((a) => a.id), ["resume", "copy-command", "copy-dir", "copy-id"])
    assert.strictEqual(rows[0].actions[0].title, "在 iTerm 里继续")
  })

  await test("所在位置：家目录下的项目不写位置，家目录本身写 ~", async () => {
    const files = disk()
    files[`${ROOT}/-Users-test-Downloads`] = { dir: true }
    files[`${ROOT}/-Users-test-Downloads/${ID.command}.jsonl`] = { text: jsonl(user("/Users/test/Downloads", "", "x"), lastPrompt("看看下载")), modified: now }
    files[`${ROOT}/-Users-test`] = { dir: true }
    files[`${ROOT}/-Users-test/${ID.empty}.jsonl`] = { text: jsonl(user("/Users/test", "", "x"), lastPrompt("家目录里")), modified: now - 1000 }
    const p = load(dir, { disk: files, home: HOME })
    const rows = plain(await p.handlers.list(""))
    assert.deepStrictEqual(rows.slice(0, 2).map((r) => r.subtitle), ["Downloads", "~"])
  })

  await test("目录：挑换算后和项目目录名对得上的 cwd，结尾没有就回开头找", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    await p.handlers.list("")
    await p.handlers.perform("resume", ID.moved)
    assert.deepStrictEqual(plain(p.terminal), [{ name: "resume", params: { dir: CN, id: ID.moved } }])
    const reads = p.fileOps.filter((o) => o.op === "read" && o.path.includes(ID.moved))
    assert.deepStrictEqual(reads.map((o) => o.options.from), ["end", "start"], "结尾一次、开头一次")
  })

  await test("结尾是一整行长输出：多读一些才找得到标题", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    await p.handlers.list("")
    const reads = p.fileOps.filter((o) => o.op === "read" && o.path.includes(ID.bigTail))
    assert.deepStrictEqual(reads.map((o) => o.options.bytes), [64 * 1024, 1024 * 1024])
  })

  await test("搜索：每个词都要出现在标题、目录或分支里，不分大小写", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    assert.deepStrictEqual(plain(await p.handlers.list("切换器")).map((r) => r.id), [ID.app])
    assert.deepStrictEqual(plain(await p.handlers.list("笔记 FEATURE")).map((r) => r.id), [ID.moved])
    assert.deepStrictEqual(plain(await p.handlers.list("dev/app 发版")).map((r) => r.id), [ID.renamed])
    assert.deepStrictEqual(plain(await p.handlers.list("没有这个")), [])
  })

  await test("回车：在会话的目录里 claude --resume", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    await p.handlers.list("")
    await p.handlers.perform("resume", ID.app)
    assert.deepStrictEqual(plain(p.terminal), [{ name: "resume", params: { dir: APP, id: ID.app } }])
    assert.deepStrictEqual(p.toasts, [])
  })

  await test("⌘↩ 的拷贝：命令、目录、会话 ID", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    await p.handlers.list("")
    await p.handlers.perform("copy-command", ID.app)
    await p.handlers.perform("copy-dir", ID.app)
    await p.handlers.perform("copy-id", ID.app)
    assert.deepStrictEqual(p.copied, [`cd ${APP} && claude --resume ${ID.app}`, APP, ID.app])
    assert.deepStrictEqual(p.toasts.map((x) => x.split(" / ")[0]), ["已拷贝命令", "已拷贝目录路径", "已拷贝会话 ID"])
    assert.deepStrictEqual(p.terminal, [], "拷贝不开终端")
  })

  await test("TabFlick 拦下了（参数不合格）：提示没能打开", async () => {
    const p = load(dir, { disk: disk(), home: HOME, terminalFails: true })
    await p.handlers.perform("resume", ID.app)
    assert.deepStrictEqual(p.toasts, ["没能在终端里打开"])
  })

  await test("找不到的会话：提示，不开终端", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    await p.handlers.perform("resume", ID.stale)
    await p.handlers.perform("resume", "not-a-session")
    assert.deepStrictEqual(p.terminal, [])
    assert.deepStrictEqual(p.toasts, ["找不到这个会话", "找不到这个会话"])
  })

  await test("两秒内再问用上次扫的；存过的会话下次加载不重读，只读变了的", async () => {
    const files = disk()
    const p = load(dir, { disk: files, home: HOME })
    await p.handlers.list("")
    const first = p.fileOps.length
    await p.handlers.list("切换")
    assert.strictEqual(p.fileOps.length, first, "打字时不重新扫")
    assert.ok(Array.isArray(p.storage.sessions) && p.storage.sessions.length === 9, "存了读过的 9 个（含接续掉的、不列的）")

    // 闲置卸掉后重新加载：只有动过的那个要重读
    files[`${ROOT}/-Users-test-Dev-app/${ID.app}.jsonl`].text += aiTitle("又改了") + "\n"
    files[`${ROOT}/-Users-test-Dev-app/${ID.app}.jsonl`].modified = now
    const again = load(dir, { disk: files, home: HOME, stored: p.storage })
    const rows = plain(await again.handlers.list(""))
    assert.strictEqual(rows[0].title, "又改了")
    const reads = again.fileOps.filter((o) => o.op === "read").map((o) => o.path)
    assert.deepStrictEqual(reads, [`${ROOT}/-Users-test-Dev-app/${ID.app}.jsonl`])
  })

  await test("大小没变、修改时间变了也重读（整个文件被改写过）", async () => {
    const files = disk()
    const p = load(dir, { disk: files, home: HOME })
    await p.handlers.list("")
    const file = files[`${ROOT}/-Users-test-Dev-app/${ID.older}.jsonl`]
    file.text = file.text.replace("修一下\\n  更新检查", "改一下\\n  更新检查")
    file.modified = now - MIN
    const again = load(dir, { disk: files, home: HOME, stored: p.storage })
    const rows = plain(await again.handlers.list(""))
    assert.ok(rows.some((r) => r.title === "改一下 更新检查"), JSON.stringify(rows.map((r) => r.title)))
  })

  await test("30 天里的会话都搜得到：300 个时排在最后的也能搜到", async () => {
    const files = disk()
    for (let i = 0; i < 300; i++) {
      const id = `bbbbbbbb-bbbb-4bbb-8bbb-${String(i).padStart(12, "0")}`
      files[`${ROOT}/-Users-test-Dev-app/${id}.jsonl`] = { text: jsonl(user(APP, "main", "x"), lastPrompt("批量会话 " + i)), modified: now - DAY - i * 60e3 }
    }
    const p = load(dir, { disk: files, home: HOME })
    assert.strictEqual(plain(await p.handlers.list("")).length, 60, "列表最多 60 行")
    assert.deepStrictEqual(plain(await p.handlers.list("批量会话 299")).map((r) => r.title), ["批量会话 299"])
  })

  await test("同时来的几次问只扫一遍", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    await Promise.all([p.handlers.list(""), p.handlers.list("a"), p.handlers.menu()])
    assert.strictEqual(p.fileOps.filter((o) => o.op === "list" && o.path === ROOT).length, 1)
  })

  await test("菜单：最近 10 个按项目分组，项目名当分组头，项目之间按最近的那个排；点了继续", async () => {
    const p = load(dir, { disk: disk(), home: HOME })
    const menu = plain(await p.handlers.menu())
    assert.deepStrictEqual(menu.map((m) => m.type === "header" ? "# " + m.text : m.title),
      ["# app", "切换器改版", "跑测试", "修一下 更新检查", "发版清单", "看看日志", "# 笔记", "整理笔记"])
    assert.deepStrictEqual(menu.filter((m) => m.action).map((m) => m.action),
      [ID.app, ID.bigTail, ID.older, ID.renamed, ID.detached, ID.moved].map((id) => "resume:" + id))
    assert.deepStrictEqual(menu.filter((m) => m.detail).map((m) => m.detail), ["2 分钟前", "20 分钟前", "3 小时前", "2 天前", "4 天前", "10 分钟前"])
    await p.handlers.action("resume:" + ID.renamed)
    assert.deepStrictEqual(plain(p.terminal), [{ name: "resume", params: { dir: APP, id: ID.renamed } }])
  })

  await test("菜单：两个项目同名（不同位置），分组头写完整路径分开", async () => {
    const files = disk()
    files[`${ROOT}/-Users-test-Work-app`] = { dir: true }
    files[`${ROOT}/-Users-test-Work-app/${ID.command}.jsonl`] = { text: jsonl(user("/Users/test/Work/app", "main", "x"), lastPrompt("另一个 app")), modified: now }
    const p = load(dir, { disk: files, home: HOME })
    const headers = plain(await p.handlers.menu()).filter((m) => m.type === "header").map((m) => m.text)
    assert.deepStrictEqual(headers, ["~/Work/app", "~/Dev/app", "笔记"])
  })

  await test("菜单标题截短", async () => {
    const files = disk()
    files[`${ROOT}/-Users-test-Dev-app/${ID.app}.jsonl`].text += customTitle("这是一个非常非常长的会话名字，长到会把菜单撑得很宽很宽很宽很宽很宽很宽很宽很宽很宽") + "\n"
    const p = load(dir, { disk: files, home: HOME })
    const menu = plain(await p.handlers.menu())
    assert.strictEqual(menu[1].title.length, 36)
    assert.ok(menu[1].title.endsWith("…"))
  })

  await test("没装 Claude Code（没有 ~/.claude/projects）：列表空着，菜单写一句", async () => {
    const p = load(dir, { disk: {}, home: HOME })
    assert.deepStrictEqual(plain(await p.handlers.list("")), [])
    assert.deepStrictEqual(plain(await p.handlers.menu()), [{ type: "note", text: "最近 30 天没有 Claude Code 会话" }])
  })

  await test("老版本 TabFlick（没有 files / terminal）：说要更新，不碰文件", async () => {
    const p = load(dir, { disk: disk(), home: HOME, features: ["enter", "clock", "app", "appSocket"] })
    assert.deepStrictEqual(plain(await p.handlers.list("")), [{ id: "update", title: "需要更新 TabFlick" }])
    assert.deepStrictEqual(plain(await p.handlers.menu()), [{ type: "note", text: "需要更新 TabFlick" }])
    await p.handlers.perform("resume", ID.app)
    assert.deepStrictEqual(p.fileOps, [])
    assert.deepStrictEqual(p.terminal, [])
  })

  await test("英文界面", async () => {
    const p = load(dir, { disk: disk(), home: HOME, locale: "en", terminalName: "Ghostty" })
    const rows = plain(await p.handlers.list(""))
    assert.strictEqual(rows[0].actions[0].title, "Resume in Ghostty")
    assert.strictEqual(plain(await p.handlers.menu())[1].detail, "2m ago")
  })

  await test("TabFlick 不认 time / 插件图标时：时间放回灰色胶囊，不给 icon", async () => {
    const p = load(dir, { disk: disk(), home: HOME, features: ["enter", "clock", "app", "appSocket", "files", "terminal"] })
    const rows = plain(await p.handlers.list(""))
    assert.strictEqual(rows[0].detail, "2 分钟前")
    assert.strictEqual(rows[0].time, undefined)
    assert.strictEqual(rows[0].icon, undefined)
  })

  await test("消息内容里出现的 \"cwd\" 不当成目录", async () => {
    const files = disk()
    // 消息正文里引用了一段 JSON：在 jsonl 里引号是转义过的，不该被认成顶层的 cwd
    files[`${ROOT}/-Users-test-Dev-app/${ID.app}.jsonl`].text += assistant(APP, "main", 'see {"cwd":"/etc","gitBranch":"evil"}') + "\n"
    const p = load(dir, { disk: files, home: HOME })
    const rows = plain(await p.handlers.list(""))
    assert.strictEqual(rows[0].subtitle, "app · main · ~/Dev")
  })

  done()
})()
