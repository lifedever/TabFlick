const assert = require("node:assert/strict")
const { load, test, done, plain } = require("../../_shared/harness")
const root = "/Users/test/.codex/sessions"
const index = "/Users/test/.codex/session_index.jsonl"
const id = "11111111-1111-4111-8111-111111111111"
const other = "22222222-2222-4222-8222-222222222222"
const cwd = "/Users/test/Code/My App"
const now = Date.now()
const disk = {}
for (const dir of [root, root + "/2025", root + "/2025/01", root + "/2025/01/02"]) disk[dir] = {dir:true}
function add(name, data, modified = now, extra = []) {
  disk[root + "/2025/01/02/rollout-" + name + ".jsonl"] = {
    text: [{type:"session_meta",payload:{id, cwd, git:{branch:"fix/menus"}, source:"vscode", ...data}}, ...extra].map(x => JSON.stringify(x)).join("\n")+"\n",
    modified,
  }
}
disk[index] = {text: [ "old", "Launch notes" ].map(thread_name => JSON.stringify({id, thread_name})).join("\n")}
add("a", {})
add("b", {id:other, source:"cli",cwd:"/Users/test/Fork/My App"}, now-1000, [
  {type:"response_item",payload:{type:"message",role:"user",content:[{text:"# AGENTS.md instructions for foo"}]}},
  {type:"event_msg",payload:{type:"user_message",message:"Find tabs"}},
])
add("c", {id:other,source:{subagent:{}}}, now+2000)
add("d", {id:other,source:"exec"}, now+1000)
add("e", {id:"bad?x=1"})
add("f", {id:other}, now-31*86400000)
add("g", {}, now-5000)
const app = () => load(__dirname+"/..", { disk })
;(async () => {
  await test("按修改时间跨月找会话，过滤子任务、无效 ID、重复和过期文件", async () => {
    const a = app()
    const list = await a.handlers.list("")
    assert.deepEqual(plain(list.map(r=>r.title)), ["Launch notes","Find tabs"])
    assert.equal(list[0].time, now)
    assert.equal(a.fileOps.some(o=>o.path.endsWith("rollout-f.jsonl")), false)
    const n = a.fileOps.length
    assert.equal((await a.handlers.list("menus NOTES code/my"))[0].id,id)
    assert.equal(a.fileOps.length,n)
    assert.deepEqual(a.requests,[])
    assert.deepEqual(a.storage,{})
  })
  await test("默认动作与菜单都按 UUID 在桌面端打开，同名项目显示不同路径", async () => {
    const a = app()
    const row = (await a.handlers.list(""))[0]
    await a.handlers.perform(row.actions[0].id,row.id)
    const menu = await a.handlers.menu()
    assert.equal(menu[0].text,"~/Code/My App")
    assert.equal(menu[2].text,"~/Fork/My App")
    await a.handlers.action(menu[1].action)
    assert.deepEqual(a.appOpened, Array(2).fill({url:"codex://threads/"+id+"?hostId=local",activate:true}))
    assert.equal(a.terminal.length,0)
  })
  await test("终端在原目录继续，复制命令不执行，伪造 ID 不打开", async () => {
    const a = app()
    await a.handlers.perform("resume",id)
    await a.handlers.perform("copy-command",id)
    await a.handlers.perform("desktop",id+"?x=1")
    assert.deepEqual(a.terminal,[{name:"resume",params:{dir:cwd,id}}])
    assert.equal(a.copied[0],"cd "+cwd+" && codex resume "+id)
    assert.equal(a.appOpened.length,0)
  })
  await test("没有索引仍可搜索 CLI 会话，未装时显示空列表", async () => {
    const copy = {...disk}
    delete copy[index]
    assert.equal((await load(__dirname+"/..",{disk:copy}).handlers.list("find tabs"))[0].id,other)
    assert.equal((await load(__dirname+"/..").handlers.list("")).length,0)
  })
  done()
})()
