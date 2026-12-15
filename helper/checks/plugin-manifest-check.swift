// JS 插件 manifest 解析和联网白名单的校验（PluginManifest.swift）。
//
// 跑法（在 helper/ 下）：
//   swiftc -parse-as-library Sources/tabflick/PluginManifest.swift checks/plugin-manifest-check.swift \
//          -o /tmp/manifestcheck && /tmp/manifestcheck
//
// manifest 是外部输入，hosts 是联网白名单：这里每一条错了都不报错，只是白名单放进了不该放的地址、
// 或者坏插件被当成好插件装上。期望值一律手写。

import Foundation

@main
struct PluginManifestCheck {
    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if !ok { failures += 1; print("✗ \(name) \(detail())") }
        }
        func parse(_ json: String) -> Result<PluginManifest, PluginManifest.Problem> {
            PluginManifest.parse(Data(json.utf8))
        }
        func problem(_ json: String) -> PluginManifest.Problem? {
            if case .failure(let p) = parse(json) { return p }
            return nil
        }

        // 正常的 manifest
        let good = """
        {"id": "stocks", "version": "1.0.0", "name": {"zh-Hans": "股票", "en": "Stocks", "ja": "株価"},
         "summary": {"zh-Hans": "行情", "en": "Quotes"}, "symbol": "chart.line.uptrend.xyaxis", "tint": "red",
         "minAppVersion": "0.26.0", "hosts": ["qt.gtimg.cn", "web.ifzq.gtimg.cn", "qt.gtimg.cn"],
         "contributes": {"menu": true, "search": true, "mode": false}}
        """
        if case .success(let m) = parse(good) {
            check("id", m.id == "stocks")
            check("zh-Hans 当 zh", m.names["zh"] == "股票" && m.names["zh-Hans"] == nil, "\(m.names)")
            check("hosts 去重保序", m.hosts == ["qt.gtimg.cn", "web.ifzq.gtimg.cn"], "\(m.hosts)")
            check("只收值为 true 的接入点", m.contributes == [.menu, .search], "\(m.contributes)")
            check("main 默认 main.js", m.main == "main.js")
            check("minAppVersion", m.minAppVersion == "0.26.0")
            check("挑名字：当前语言", PluginManifest.pick(m.names, language: "ja") == "株価")
            check("挑名字：繁中退简中", PluginManifest.pick(m.names, language: "zh-Hant") == "股票")
            check("挑名字：没有的语言退英文", PluginManifest.pick(m.names, language: "de") == "Stocks")
        } else {
            check("正常 manifest 能解析", false, "\(parse(good))")
        }
        check("只有一个字符串的名字当英文",
              { if case .success(let m) = parse(#"{"id":"ab","version":"1","name":"Hello"}"#) { return m.names == ["en": "Hello"] }; return false }())
        check("挑名字：只有别的语言时取固定的一个",
              PluginManifest.pick(["ja": "株", "de": "Aktie"], language: "fr") == "Aktie")

        // 列表接入点：对象带名字、关键词、占位、空状态；true 也算开
        let listJSON = """
        {"id":"stocks","version":"1","name":"Stocks","contributes":{"list":{"title":{"zh-Hans":"股票","en":"Stocks"},
         "keywords":["gp"," gp ","stock","",1,"\(String(repeating: "x", count: 40))"],"placeholder":"Search","empty":{"en":"Nothing"}}}}
        """
        if case .success(let m) = parse(listJSON) {
            check("list 对象算开", m.contributes == [.list])
            check("list 名字", m.listTitles == ["zh": "股票", "en": "Stocks"], "\(m.listTitles)")
            check("关键词去空白去重、丢非字符串、截长", m.listKeywords == ["gp", "stock", String(repeating: "x", count: 30)], "\(m.listKeywords)")
            check("占位一个字符串当英文", m.listPlaceholders == ["en": "Search"])
            check("空状态", m.listEmpty == ["en": "Nothing"])
        } else {
            check("list 能解析", false, "\(parse(listJSON))")
        }
        check("list: true 也算开",
              { if case .success(let m) = parse(#"{"id":"ab","version":"1","name":"x","contributes":{"list":true}}"#) { return m.contributes == [.list] && m.listTitles.isEmpty }; return false }())
        check("list: false 不算",
              { if case .success(let m) = parse(#"{"id":"ab","version":"1","name":"x","contributes":{"list":false}}"#) { return m.contributes.isEmpty }; return false }())

        // 设置项（下拉框）
        let choiceJSON = #"""
        {"id":"ab","version":"1","name":"x","settings":{"upDownColors":true,"choices":[
          {"key":"feed","title":{"zh-Hans":"看什么","en":"Show"},"default":"latest",
           "options":[{"value":"hot","title":"Hot"},{"value":"latest","title":{"zh-Hans":"最新"}},{"value":"hot","title":"dup"}]},
          {"key":"count","title":"Items","default":"99","options":[{"value":"5"},{"value":"10"}]},
          {"key":"bad key","title":"x","options":[{"value":"a"},{"value":"b"}]},
          {"key":"one","title":"x","options":[{"value":"a"}]},
          {"key":"feed","title":"dup","options":[{"value":"a"},{"value":"b"}]}
        ]}}
        """#
        if case .success(let m) = parse(choiceJSON) {
            check("upDownColors", m.usesUpDownColors)
            check("只留合规的设置项", m.choices.map(\.key) == ["feed", "count"], "\(m.choices.map(\.key))")
            check("选项去重", m.choices.first?.options.map(\.value) == ["hot", "latest"])
            check("默认值", m.choices.first?.defaultValue == "latest")
            check("默认值不在选项里用第一个", m.choices.last?.defaultValue == "5")
            check("没写标题的选项用值", m.choices.last?.options.first?.titles == ["en": "5"])
            check("标题 zh-Hans 当 zh", m.choices.first?.titles["zh"] == "看什么")
        } else {
            check("设置项能解析", false, "\(parse(choiceJSON))")
        }

        // 要用户填的文字 + 链接
        let inputJSON = #"""
        {"id":"ab","version":"1","name":"x","settings":{
          "choices":[{"key":"unit","title":"Unit","options":[{"value":"c"},{"value":"f"}]}],
          "inputs":[
            {"key":"host","title":{"zh-Hans":"API Host","en":"API Host"},"placeholder":"abc.qweatherapi.com","note":{"zh-Hans":"控制台里看"}},
            {"key":"key","title":"API Key","secret":true},
            {"key":"unit","title":"和下拉框撞了"},
            {"key":"no title"},
            {"key":"notitle"},
            {"key":"host","title":"dup"}
          ],
          "links":[
            {"title":"Console","url":"https://console.qweather.com/"},
            {"title":"http","url":"http://console.qweather.com/"},
            {"title":"account","url":"https://user:pw@evil.com/"},
            {"url":"https://no-title.com/"},
            {"title":"js","url":"javascript:alert(1)"}
          ]}}
        """#
        if case .success(let m) = parse(inputJSON) {
            check("只留合规的输入项", m.inputs.map(\.key) == ["host", "key"], "\(m.inputs.map(\.key))")
            check("密码框", m.inputs.map(\.secret) == [false, true])
            check("占位、说明", m.inputs.first?.placeholders == ["en": "abc.qweatherapi.com"] && m.inputs.first?.notes == ["zh": "控制台里看"])
            check("链接只留 https、不带账号、有标题的", m.links.map(\.url.absoluteString) == ["https://console.qweather.com/"],
                  "\(m.links.map(\.url.absoluteString))")
        } else {
            check("输入项能解析", false, "\(parse(inputJSON))")
        }

        // 坏输入
        check("不是 JSON", problem("not json") == .notJSON)
        check("顶层是数组", problem("[1,2]") == .notJSON)
        check("缺 id", problem(#"{"version":"1","name":"x"}"#) == .missing("id"))
        check("id 带斜杠（会变成目录穿越）", problem(#"{"id":"../evil","version":"1","name":"x"}"#) == .badID("../evil"))
        check("id 大写", problem(#"{"id":"Stocks","version":"1","name":"x"}"#) == .badID("Stocks"))
        check("id 数字开头", problem(#"{"id":"1stocks","version":"1","name":"x"}"#) == .badID("1stocks"))
        check("id 一个字", problem(#"{"id":"a","version":"1","name":"x"}"#) == .badID("a"))
        check("版本带字母", problem(#"{"id":"ab","version":"1.0.0-beta","name":"x"}"#) == .badVersion("1.0.0-beta"))
        check("版本空段", problem(#"{"id":"ab","version":"1..0","name":"x"}"#) == .badVersion("1..0"))
        check("版本全角数字", problem(#"{"id":"ab","version":"１.0","name":"x"}"#) == .badVersion("１.0"))
        check("没有名字", problem(#"{"id":"ab","version":"1","name":{"en":""}}"#) == .noName)
        check("主机带协议", problem(#"{"id":"ab","version":"1","name":"x","hosts":["https://a.com"]}"#) == .badHost("https://a.com"))
        check("主机带端口", problem(#"{"id":"ab","version":"1","name":"x","hosts":["a.com:8080"]}"#) == .badHost("a.com:8080"))
        check("主机带路径", problem(#"{"id":"ab","version":"1","name":"x","hosts":["a.com/x"]}"#) == .badHost("a.com/x"))
        check("通配整个顶级域", problem(#"{"id":"ab","version":"1","name":"x","hosts":["*.com"]}"#) == .badHost("*.com"))
        check("通配在中间", problem(#"{"id":"ab","version":"1","name":"x","hosts":["a.*.com"]}"#) == .badHost("a.*.com"))
        check("两层通配", problem(#"{"id":"ab","version":"1","name":"x","hosts":["*.*.a.com"]}"#) == .badHost("*.*.a.com"))
        check("通配不带点", problem(#"{"id":"ab","version":"1","name":"x","hosts":["*a.com"]}"#) == .badHost("*a.com"))
        check("子域名通配可以",
              { if case .success(let m) = parse(#"{"id":"ab","version":"1","name":"x","hosts":["*.qweatherapi.com"]}"#) { return m.hosts == ["*.qweatherapi.com"] }; return false }())
        check("主机只有一段", problem(#"{"id":"ab","version":"1","name":"x","hosts":["localhost"]}"#) == .badHost("localhost"))
        check("主机大写", problem(#"{"id":"ab","version":"1","name":"x","hosts":["A.com"]}"#) == .badHost("A.com"))
        check("主机空段", problem(#"{"id":"ab","version":"1","name":"x","hosts":["a..com"]}"#) == .badHost("a..com"))
        check("不认识的接入点", problem(#"{"id":"ab","version":"1","name":"x","contributes":{"tray":true}}"#) == .unknownContribution("tray"))
        check("入口往上走", problem(#"{"id":"ab","version":"1","name":"x","main":"../x.js"}"#) == .missing("main"))
        check("入口绝对路径", problem(#"{"id":"ab","version":"1","name":"x","main":"/tmp/x.js"}"#) == .missing("main"))
        check("入口不是 js", problem(#"{"id":"ab","version":"1","name":"x","main":"x.sh"}"#) == .missing("main"))
        // 图标：写了就得是插件目录里的 .svg / .png
        check("图标可以",
              { if case .success(let m) = parse(#"{"id":"ab","version":"1","name":"x","icon":"icons/icon.SVG"}"#) { return m.icon == "icons/icon.SVG" }; return false }())
        check("没写图标是 nil",
              { if case .success(let m) = parse(#"{"id":"ab","version":"1","name":"x"}"#) { return m.icon == nil }; return false }())
        check("图标往上走", problem(#"{"id":"ab","version":"1","name":"x","icon":"../icon.svg"}"#) == .badIcon("../icon.svg"))
        check("图标绝对路径", problem(#"{"id":"ab","version":"1","name":"x","icon":"/tmp/icon.png"}"#) == .badIcon("/tmp/icon.png"))
        check("图标不是 svg / png", problem(#"{"id":"ab","version":"1","name":"x","icon":"icon.gif"}"#) == .badIcon("icon.gif"))
        check("图标空段", problem(#"{"id":"ab","version":"1","name":"x","icon":"a//icon.svg"}"#) == .badIcon("a//icon.svg"))
        check("图标不是字符串", problem(#"{"id":"ab","version":"1","name":"x","icon":1}"#) == .badIcon("1"))
        check("入口在子目录可以",
              { if case .success(let m) = parse(#"{"id":"ab","version":"1","name":"x","main":"lib/x.js"}"#) { return m.main == "lib/x.js" }; return false }())

        // 联网白名单
        let hosts = ["qt.gtimg.cn", "fundmobapi.eastmoney.com"]
        func allows(_ s: String) -> Bool { PluginNetPolicy.allows(URL(string: s)!, hosts: hosts) }
        check("放行声明过的 https", allows("https://qt.gtimg.cn/q=sh600519"))
        check("主机不分大小写", allows("https://QT.gtimg.cn/q=1"))
        check("http 不放", !allows("http://qt.gtimg.cn/q=1"))
        check("子域名不放（不认通配）", !allows("https://x.qt.gtimg.cn/"))
        check("父域名不放", !allows("https://gtimg.cn/"))
        check("后缀相同的别家不放", !allows("https://evilqt.gtimg.cn/"))
        check("借白名单主机名做账号不放", !allows("https://qt.gtimg.cn@evil.com/"))
        check("带账号不放", !allows("https://user:pw@qt.gtimg.cn/"))
        check("指定端口不放", !allows("https://qt.gtimg.cn:8443/"))
        check("file 不放", !allows("file:///etc/passwd"))
        check("没声明的不放", !allows("https://hq.sinajs.cn/list=sh600519"))

        // 子域名通配（和风天气每个账号一个域名）
        func allowsWild(_ s: String) -> Bool { PluginNetPolicy.allows(URL(string: s)!, hosts: ["*.qweatherapi.com"]) }
        check("通配放子域名", allowsWild("https://abc123.re.qweatherapi.com/geo/v2/city/lookup"))
        check("通配放一层子域名", allowsWild("https://abc.qweatherapi.com/"))
        check("通配不放它自己", !allowsWild("https://qweatherapi.com/"))
        check("通配不放后缀相同的别家", !allowsWild("https://evilqweatherapi.com/"))
        check("通配不放拿它当前缀的别家", !allowsWild("https://abc.qweatherapi.com.evil.com/"))
        check("通配照样不放 http", !allowsWild("http://abc.qweatherapi.com/"))
        check("通配照样不放端口", !allowsWild("https://abc.qweatherapi.com:8443/"))

        // App 插件（2026-11-26）：app、commands、固定脚本。这些决定插件能指挥谁、能跑什么，写错了就是放进了病毒
        let appGood = #"""
        {"id":"amphetamine","version":"1.0.0","name":"Amphetamine","hosts":[],
         "app":{"bundleId":"com.if.Amphetamine","schemes":["amphetamine"],
                "scripts":{"start":"start new session","end":"if session is active then\nend session\nreturn \"ended\"\nend if\nreturn \"none\""}},
         "contributes":{"menu":true,"commands":[
           {"id":"start","title":{"zh-Hans":"开始新会话","en":"Start New Session"},"keywords":["start"," 开始 ","start"],"symbol":"play.fill"},
           {"id":"end","title":"End Current Session"}]}}
        """#
        if case .success(let m) = parse(appGood) {
            check("app bundleId", m.app?.bundleID == "com.if.Amphetamine")
            check("app schemes", m.app?.schemes == ["amphetamine"])
            check("app scripts", m.app?.scripts["start"] == "start new session" && m.app?.scripts.count == 2)
            check("commands 顺序", m.commands.map(\.id) == ["start", "end"])
            check("命令关键词去空白去重", m.commands.first?.keywords == ["start", "开始"], "\(m.commands.first?.keywords ?? [])")
            check("commands 记进 contributes", m.contributes.contains(.commands) && m.contributes.contains(.menu))
            check("命令标题只给字符串当英文", m.commands.last?.titles == ["en": "End Current Session"])
        } else {
            check("App 插件 manifest 解析", false, "\(parse(appGood))")
        }
        func withApp(_ app: String, commands: String = #"[{"id":"a","title":"A"}]"#, hosts: String = "[]") -> String {
            #"{"id":"ab","version":"1","name":"x","hosts":\#(hosts),"app":\#(app),"contributes":{"commands":\#(commands)}}"#
        }
        func script(_ body: String) -> String { withApp(#"{"bundleId":"com.x.y","scripts":{"s":"\#(body)"}}"#) }
        check("命令要有 app", problem(#"{"id":"ab","version":"1","name":"x","contributes":{"commands":[{"id":"a","title":"A"}]}}"#)
              == .badCommand("commands need an app"))
        check("commands 不是数组拦下", problem(#"{"id":"ab","version":"1","name":"x","app":{"bundleId":"com.x.y"},"contributes":{"commands":true}}"#) != nil)
        check("苹果自己的 App 拦下", problem(withApp(#"{"bundleId":"com.apple.Terminal"}"#)) != nil)
        check("苹果自己的 App 不分大小写", problem(withApp(#"{"bundleId":"COM.APPLE.systemevents"}"#)) != nil)
        check("bundleId 带引号拦下", problem(withApp(#"{"bundleId":"com.x\"y"}"#)) != nil)
        check("bundleId 只有一段拦下", problem(withApp(#"{"bundleId":"xyz"}"#)) != nil)
        check("file scheme 拦下", problem(withApp(#"{"bundleId":"com.x.y","schemes":["file"]}"#)) != nil)
        check("http scheme 拦下", problem(withApp(#"{"bundleId":"com.x.y","schemes":["https"]}"#)) != nil)
        check("系统设置 scheme 拦下", problem(withApp(#"{"bundleId":"com.x.y","schemes":["x-apple.systempreferences"]}"#)) != nil)
        check("大写 scheme 拦下", problem(withApp(#"{"bundleId":"com.x.y","schemes":["CleanShot"]}"#)) != nil)
        check("命令 id 重复拦下", problem(withApp(#"{"bundleId":"com.x.y"}"#, commands: #"[{"id":"a","title":"A"},{"id":"a","title":"B"}]"#)) != nil)
        check("命令没标题拦下", problem(withApp(#"{"bundleId":"com.x.y"}"#, commands: #"[{"id":"a"}]"#)) != nil)
        check("命令 id 带点拦下", problem(withApp(#"{"bundleId":"com.x.y"}"#, commands: #"[{"id":"a.b","title":"A"}]"#)) != nil)
        check("能跑脚本的插件不许联网", problem(withApp(#"{"bundleId":"com.x.y","scripts":{"s":"start"}}"#, hosts: #"["a.com"]"#)) != nil)
        check("不跑脚本的 App 插件可以联网", problem(withApp(#"{"bundleId":"com.x.y"}"#, hosts: #"["a.com"]"#)) == nil)
        check("正常脚本放行", problem(script("start new session")) == nil)
        for (name, body) in [("do shell script", "do shell script \\\"ls\\\""), ("tell 别的 App", "tell application \\\"Finder\\\""),
                             ("run script", "run script \\\"x\\\""), ("原始事件", "«event sysoexec»"),
                             ("竖线标识符", "|tell| x"), ("反斜杠", "a \\\\ b"), ("全角伪装", "ｔｅｌｌ x"),
                             ("弹框", "display dialog \\\"pw\\\""), ("me", "me"), ("path to", "path to desktop"),
                             ("字符串里的也拦", "return \\\"shell\\\""), ("大写也拦", "DO SHELL SCRIPT"), ("空脚本", "  ")] {
            check("脚本拦下：\(name)", problem(script(body)) != nil, body)
        }
        check("脚本超长拦下", problem(script(String(repeating: "a ", count: 1001))) != nil)
        check("脚本名不合规拦下", problem(withApp(#"{"bundleId":"com.x.y","scripts":{"a b":"start"}}"#)) != nil)
        check("包脚本：外面套 tell application id", PluginScriptPolicy.wrapped("a\nb", bundleID: "com.x.y")
              == ["tell application id \"com.x.y\"", "a", "b", "end tell"])

        // App 插件的本机 socket（2026-12-02）：只许 ~/Library/Application Support 下的 .sock，防插件去连 docker.sock 这类
        func socket(_ list: String) -> String { withApp(#"{"bundleId":"com.x.y","sockets":\#(list)}"#) }
        if case .success(let m) = parse(socket(#"["~/Library/Application Support/Muxy Dev/agents.sock","~/Library/Application Support/Muxy Dev/agents.sock"]"#)) {
            check("socket 放行、重复的只留一个", m.app?.sockets == ["~/Library/Application Support/Muxy Dev/agents.sock"])
        } else {
            check("socket 放行", false)
        }
        check("没写 sockets 是空的", (try? parse(withApp(#"{"bundleId":"com.x.y"}"#)).get())?.app?.sockets == [])
        for (name, path) in [("系统目录", "/var/run/docker.sock"), ("绝对路径伪装", "/Users/me/Library/Application Support/x.sock"),
                             ("别的家目录位置", "~/.docker/run/docker.sock"), ("往上跳", "~/Library/Application Support/../../.docker/docker.sock"),
                             ("当前目录段", "~/Library/Application Support/./x.sock"), ("空段", "~/Library/Application Support//x.sock"),
                             ("不是 .sock", "~/Library/Application Support/x/agents"), ("只有根目录", "~/Library/Application Support/.sock"), ("直接放在根目录", "~/Library/Application Support/x.sock"),
                             ("文件名只有后缀", "~/Library/Application Support/x/.sock"),
                             ("反斜杠", "~/Library/Application Support/a\\b.sock")] {
            check("socket 拦下：\(name)", problem(socket("[\"\(path)\"]")) != nil, path)
        }
        check("socket 不是字符串拦下", problem(socket("[1]")) != nil)
        check("socket 超过 4 个拦下", problem(socket("[" + (1...5).map { "\"~/Library/Application Support/a/\($0).sock\"" }.joined(separator: ",") + "]")) != nil)
        check("展开到家目录下", PluginApp.expandSocket("~/Library/Application Support/Muxy Dev/agents.sock")
              == NSHomeDirectory() + "/Library/Application Support/Muxy Dev/agents.sock")
        check("不合规的不展开", PluginApp.expandSocket("/var/run/docker.sock") == nil)

        // 读本机文件（2026-12-15，Claude Code 插件）：只读、家目录下具体的目录、隐私和钥匙的目录不收、不许联网
        func withFiles(_ list: String, hosts: String = "[]") -> String {
            #"{"id":"files","version":"1.0.0","name":"F","hosts":\#(hosts),"files":\#(list)}"#
        }
        if case .success(let m) = parse(withFiles(#"["~/.claude/projects","~/.claude/projects"]"#)) {
            check("files 放行、重复的只留一个", m.files == ["~/.claude/projects"])
            check("读文件的插件算碰本机数据", m.touchesLocalData)
        } else {
            check("files 放行", false)
        }
        check("没写 files 是空的、不算碰本机数据", (try? parse(withFiles("[]")).get()).map { $0.files.isEmpty && !$0.touchesLocalData } == true)
        for (name, path) in [("家目录本身", "~"), ("家目录带斜杠", "~/"), ("绝对路径", "/etc"), ("绝对路径伪装", "/Users/me/.claude"),
                             ("往上跳", "~/.claude/../.ssh"), ("当前目录段", "~/./.claude"), ("空段", "~//.claude"), ("结尾斜杠", "~/.claude/"),
                             ("文稿", "~/Documents/x"), ("文稿大小写", "~/documents"), ("下载", "~/Downloads"), ("桌面", "~/Desktop"),
                             ("Library", "~/Library/Application Support/X"), (".ssh", "~/.ssh"), (".aws", "~/.aws/credentials"),
                             (".config", "~/.config/gh"), ("反斜杠", "~/a\\b"), ("不带 ~", ".claude")] {
            check("files 拦下：\(name)", problem(withFiles("[\"\(path)\"]")) != nil, path)
        }
        check("files 不是字符串拦下", problem(withFiles("[1]")) != nil)
        check("files 超过 4 个拦下", problem(withFiles("[" + (1...5).map { "\"~/.x\($0)\"" }.joined(separator: ",") + "]")) != nil)
        check("能读文件的插件不许联网", problem(withFiles(#"["~/.claude/projects"]"#, hosts: #"["api.example.com"]"#)) != nil)
        check("路径段比较：bc 不在 b 里", !PluginFilePolicy.contains("/a/bc", in: "/a/b") && PluginFilePolicy.contains("/a/b/c", in: "/a/b")
              && PluginFilePolicy.contains("/a/b", in: "/a/b"))

        // 在终端里执行命令（2026-12-15）：命令写死、参数整项占位、三种类型、不许 - 开头、程序名有禁用名单、不许联网
        let resume = #"{"resume":{"directory":"{dir}","command":["claude","--resume","{id}"],"params":{"dir":"directory","id":"uuid"}}}"#
        func withTerminal(_ table: String, hosts: String = "[]") -> String {
            #"{"id":"term","version":"1.0.0","name":"T","hosts":\#(hosts),"terminal":\#(table)}"#
        }
        func command(_ json: String) -> PluginTerminalCommand? { (try? parse(withTerminal(json)).get())?.terminal.first }
        if let c = command(resume) {
            check("terminal 解析：目录参数、程序名、占位", c.name == "resume" && c.directory == "dir"
                  && c.command == [.literal("claude"), .literal("--resume"), .param("id")] && c.params == ["dir": .directory, "id": .uuid])
            let id = "fbef61cd-4cf4-4c2e-b7a5-ae3865e72a32"
            let home = "/Users/me"
            let r = c.request(["dir": "/Users/me/Documents/Dev/TabFlick", "id": id], home: home)
            check("拼出来的一行：家目录写成 ~、安全字符不加引号", r?.line == "cd ~/Documents/Dev/TabFlick && claude --resume \(id)", r?.line ?? "nil")
            check("不带 cd 的那段", r?.command == "claude --resume \(id)" && r?.directory == "/Users/me/Documents/Dev/TabFlick")
            check("目录里有空格、单引号、$、;：整段单引号，单引号转义",
                  c.request(["dir": "/Users/me/My Dir/it's $HOME; rm -rf", "id": id], home: home)?.line
                  == "cd ~/'My Dir/it'\\''s $HOME; rm -rf' && claude --resume \(id)",
                  c.request(["dir": "/Users/me/My Dir/it's $HOME; rm -rf", "id": id], home: home)?.line ?? "nil")
            check("家目录本身写成 ~", c.request(["dir": "/Users/me", "id": id], home: home)?.line.hasPrefix("cd ~ && ") == true)
            check("家目录外的原样", c.request(["dir": "/opt/x", "id": id], home: home)?.line.hasPrefix("cd /opt/x && ") == true)
            check("前缀相同的兄弟目录不当成家目录", c.request(["dir": "/Users/mex", "id": id], home: home)?.line.hasPrefix("cd /Users/mex && ") == true)
            check("中文目录加引号", c.request(["dir": "/Users/me/文档", "id": id], home: home)?.line.hasPrefix("cd ~/'文档' && ") == true)
            check("会话 ID 不是 UUID 拒绝", c.request(["dir": "/x", "id": "--dangerously-skip-permissions"], home: home) == nil)
            check("会话 ID 带别的字符拒绝", c.request(["dir": "/x", "id": "fbef61cd-4cf4-4c2e-b7a5-ae3865e72a3;"], home: home) == nil)
            check("目录不是绝对路径拒绝", c.request(["dir": "x", "id": id], home: home) == nil)
            check("目录带 .. 拒绝", c.request(["dir": "/Users/me/../root", "id": id], home: home) == nil)
            check("目录带换行拒绝", c.request(["dir": "/x\nrm -rf ~", "id": id], home: home) == nil)
            check("目录带反斜杠拒绝（fish 单引号里认 \\'）", c.request(["dir": "/x\\'; rm -rf ~ #", "id": id], home: home) == nil)
            check("缺参数拒绝", c.request(["id": id], home: home) == nil)
            check("多出没声明的参数拒绝", c.request(["dir": "/x", "id": id, "extra": "1"], home: home) == nil)
        } else {
            check("terminal 解析", false)
        }
        let word = #"{"w":{"command":["tool","{w}"],"params":{"w":"word"}}}"#
        if let c = command(word) {
            check("没写 directory 就不 cd", c.request(["w": "abc"], home: "/Users/me")?.line == "tool abc")
            check("词不许 - 开头", c.request(["w": "-rf"], home: "/Users/me") == nil)
            check("词不许带空格", c.request(["w": "a b"], home: "/Users/me") == nil)
            check("词不许超长", c.request(["w": String(repeating: "a", count: 65)], home: "/Users/me") == nil)
        } else {
            check("word 参数解析", false)
        }
        check("= 开头的值加引号（zsh 会展开 =cmd）", PluginShell.quote("=ls", home: "") == "'=ls'")
        check("~ 开头的字面量加引号（不让 shell 展开）", PluginShell.quote("~root", home: "") == "'~root'")
        check("空串加引号", PluginShell.quote("", home: "") == "''")
        for (name, json) in [
            ("程序名是 shell", #"{"a":{"command":["bash","-c","x"]}}"#),
            ("程序名是 shell（大写）", #"{"a":{"command":["ZSH"]}}"#),
            ("程序名是带版本的解释器", #"{"a":{"command":["python3.12","x"]}}"#),
            ("程序名带路径", #"{"a":{"command":["/bin/rm","x"]}}"#),
            ("程序名是 osascript", #"{"a":{"command":["osascript"]}}"#),
            ("程序名是 curl", #"{"a":{"command":["curl","x"]}}"#),
            ("程序名是 sudo", #"{"a":{"command":["sudo","x"]}}"#),
            ("程序名是占位", #"{"a":{"command":["{p}"],"params":{"p":"word"}}}"#),
            ("用了没声明的参数", #"{"a":{"command":["tool","{p}"]}}"#),
            ("半个占位", #"{"a":{"command":["tool","--id={p}"],"params":{"p":"word"}}}"#),
            ("字面量带非 ASCII", #"{"a":{"command":["tool","ｘ"]}}"#),
            ("字面量带换行", #"{"a":{"command":["tool","a\nb"]}}"#),
            ("参数类型认不出", #"{"a":{"command":["tool","{p}"],"params":{"p":"path"}}}"#),
            ("directory 指向不是目录类型的参数", #"{"a":{"directory":"{p}","command":["tool"],"params":{"p":"word"}}}"#),
            ("directory 不是占位", #"{"a":{"directory":"/tmp","command":["tool"]}}"#),
            ("command 是空的", #"{"a":{"command":[]}}"#),
            ("命令名不合规", #"{"a b":{"command":["tool"]}}"#),
        ] {
            check("terminal 拦下：\(name)", problem(withTerminal(json)) != nil, json)
        }
        check("能开终端的插件不许联网", problem(withTerminal(resume, hosts: #"["api.example.com"]"#)) != nil)
        check("能开终端的插件算碰本机数据", (try? parse(withTerminal(resume)).get())?.touchesLocalData == true)
        check("禁用名单里有常见的 shell 和解释器", ["sh", "zsh", "bash", "node", "osascript", "rm", "curl"].allSatisfy {
            !PluginTerminalCommand.isAllowedProgram($0) })
        check("claude 是允许的程序名", PluginTerminalCommand.isAllowedProgram("claude"))

        // Muxy 建终端挑哪个项目：包含这个目录、路径最长的；都不包含用主目录项目；没有主目录项目用第一个
        let muxy = [MuxyProjects.Project(id: "home", directory: "/Users/me", isHome: true),
                    MuxyProjects.Project(id: "dev", directory: "/Users/me/Dev", isHome: false),
                    MuxyProjects.Project(id: "app", directory: "/Users/me/Dev/app", isHome: false),
                    MuxyProjects.Project(id: "app2", directory: "/Users/me/Dev/app2", isHome: false)]
        check("Muxy：取路径最长的那个", MuxyProjects.pick(muxy, for: "/Users/me/Dev/app/src") == "app")
        check("Muxy：目录本身就是项目", MuxyProjects.pick(muxy, for: "/Users/me/Dev/app") == "app")
        check("Muxy：前缀相同的兄弟不算", MuxyProjects.pick(muxy, for: "/Users/me/Dev/app3") == "dev")
        check("Muxy：都不包含用主目录项目", MuxyProjects.pick(muxy.filter { $0.id != "home" } + [muxy[0]], for: "/opt/x") == "home")
        check("Muxy：没给目录用主目录项目", MuxyProjects.pick(muxy, for: nil) == "home")
        check("Muxy：没有主目录项目用第一个", MuxyProjects.pick(Array(muxy.dropFirst()), for: "/opt/x") == "dev")
        check("Muxy：一个项目都没有是 nil", MuxyProjects.pick([], for: "/x") == nil)

        if failures == 0 { print("全部通过") } else { fatalError("\(failures) 条没过") }
    }
}
