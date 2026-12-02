// JS 插件运行时的校验（JSPluginRuntime.swift）：调用和 Promise、异常、联网白名单、storage、执行时限。
//
// 跑法（在 helper/ 下；Log.swift 会写日志文件，家目录指走，别冲掉正在跑的 TabFlick 的日志）：
//   swiftc -parse-as-library Sources/tabflick/PluginManifest.swift Sources/tabflick/JSPluginRuntime.swift \
//          Sources/tabflick/Log.swift checks/plugin-runtime-check.swift -o /tmp/runtimecheck \
//     && CFFIXED_USER_HOME=/tmp/x /tmp/runtimecheck
// 加 CHECK_NETWORK=1 再跑两条真联网的（腾讯行情的 GBK 解码、跳到别的主机的重定向被拦）。

import AppKit
import Foundation

@main
struct PluginRuntimeCheck {
    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if !ok { failures += 1; print("✗ \(name) \(detail())") }
        }

        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tabflick-runtime-check-\(getpid())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func runtime(_ script: String, hosts: [String] = ["qt.gtimg.cn"], storage: URL? = nil, idle: TimeInterval = 600) -> JSPluginRuntime {
            let dir = root.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? script.write(to: dir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
            let hostList = hosts.map { "\"\($0)\"" }.joined(separator: ",")
            let manifest = try! PluginManifest.parse(Data("""
                {"id":"check","version":"1.0.0","name":"Check","hosts":[\(hostList)]}
                """.utf8)).get()
            return JSPluginRuntime(manifest: manifest, directory: dir, storageFile: storage, language: "zh", bridge: .init(),
                                   idleUnload: idle)
        }
        /// 调一次，转着主线程的运行循环等结果（回调在主线程）。
        func call(_ rt: JSPluginRuntime, _ name: String, _ args: [Any] = [], timeout: TimeInterval = 5) -> (done: Bool, value: Any?) {
            var result: (Bool, Any?) = (false, nil)
            rt.call(name, args) { value in result = (true, value) }
            let deadline = Date().addingTimeInterval(timeout)
            while !result.0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return result
        }

        // 调用和返回值
        let basic = runtime("""
            tabflick.register({
              add: (a, b) => a + b,
              later: async () => ({ x: 1, list: [1, 2] }),
              boom: () => { throw new Error("boom") },
              nope: () => Promise.reject(new Error("no")),
              locale: () => tabflick.locale,
              features: () => tabflick.features.join(","),
              wait: () => new Promise(r => setTimeout(() => r("done"), 50)),
            })
            """)
        check("同步返回值", (call(basic, "add", [2, 3]).value as? NSNumber)?.intValue == 5)
        let later = call(basic, "later").value as? [String: Any]
        check("Promise 的结果", (later?["x"] as? NSNumber)?.intValue == 1 && (later?["list"] as? [Any])?.count == 2, "\(String(describing: later))")
        let boom = call(basic, "boom")
        check("抛异常回调 nil", boom.done && boom.value == nil)
        let nope = call(basic, "nope")
        check("Promise 拒绝回调 nil", nope.done && nope.value == nil)
        let missing = call(basic, "missing")
        check("没注册的函数回调 nil", missing.done && missing.value == nil)
        check("异常之后还能接着调", (call(basic, "add", [1, 1]).value as? NSNumber)?.intValue == 2)
        check("locale", call(basic, "locale").value as? String == "zh")
        // 插件靠它判断能不能给多层列表、走秒的钟（老版本没有这一项）
        check("features", call(basic, "features").value as? String == "enter,clock,app,appSocket")
        check("setTimeout", call(basic, "wait").value as? String == "done")

        // 加载失败
        let silent = runtime("var x = 1")
        let noRegister = call(silent, "anything")
        check("没调 register 回调 nil", noRegister.done && noRegister.value == nil)
        let broken = runtime("tabflick.register({ a: () => 1 }) ; this is not js")
        let brokenCall = call(broken, "a")
        check("语法错回调 nil", brokenCall.done && brokenCall.value == nil)

        // 联网白名单（不出网：被拦的请求根本不发出去）
        let net = runtime("""
            async function attempt(url) {
              // 只传网址（最常见的写法）；回拒绝原因，别把 TypeError 也当成「拦下了」
              try { await tabflick.fetch(url); return "sent" } catch (e) { return String(e) }
            }
            tabflick.register({ attempt })
            """)
        let blocked = "blocked: not in manifest hosts"
        check("没声明的主机被拦", call(net, "attempt", ["https://hq.sinajs.cn/list=sh600519"]).value as? String == blocked)
        check("http 被拦", call(net, "attempt", ["http://qt.gtimg.cn/q=sh600519"]).value as? String == blocked)
        check("子域名被拦", call(net, "attempt", ["https://x.qt.gtimg.cn/"]).value as? String == blocked)
        check("带端口被拦", call(net, "attempt", ["https://qt.gtimg.cn:8443/"]).value as? String == blocked)
        check("借主机名当账号被拦", call(net, "attempt", ["https://qt.gtimg.cn@evil.example/"]).value as? String == blocked)

        // 放行的主机、只传网址：请求要真的发出去（.invalid 是保留域名，一定解析不到，回来的是网络错误）。
        // 只传网址时 options 是 JS 的 undefined，读它的属性会抛 TypeError —— 被拦的地址走不到这一步，得单测
        let unreachable = runtime("""
            tabflick.register({ attempt: async (url) => { try { await tabflick.fetch(url); return "sent" } catch (e) { return String(e) } } })
            """, hosts: ["nonexistent.invalid"])
        let sent = call(unreachable, "attempt", ["https://nonexistent.invalid/"], timeout: 20).value as? String ?? "nil"
        check("只传网址也能发请求", !sent.contains("TypeError") && !sent.contains("blocked") && sent != "nil", sent)

        // storage：存得进、读得回、重开还在；不收 JSON 表示不了的
        let file = root.appendingPathComponent("data/check.json")
        let store = runtime("""
            tabflick.register({
              save: () => tabflick.storage.set("k", { a: [1, 2], s: "股票" }),
              load: () => tabflick.storage.get("k"),
              saveFn: () => tabflick.storage.set("f", () => 1),
              drop: () => { tabflick.storage.remove("k"); return tabflick.storage.get("k") === undefined },
            })
            """, storage: file)
        check("storage.set 返回 true", (call(store, "save").value as? NSNumber)?.boolValue == true)
        let loaded = call(store, "load").value as? [String: Any]
        check("storage.get 读回来", loaded?["s"] as? String == "股票", "\(String(describing: loaded))")
        check("存函数被拒", (call(store, "saveFn").value as? NSNumber)?.boolValue == false)
        let reopened = runtime("tabflick.register({ load: () => tabflick.storage.get(\"k\") })", storage: file)
        check("重开还在", ((call(reopened, "load").value as? [String: Any])?["a"] as? [Any])?.count == 2)
        check("storage.remove", (call(store, "drop").value as? NSNumber)?.boolValue == true)

        // 执行时限：死循环要被掐断，之后插件还能用
        let spin = runtime("tabflick.register({ spin: () => { while (true) {} }, ok: () => 7 })")
        let started = Date()
        let spun = call(spin, "spin", timeout: 10)
        let took = Date().timeIntervalSince(started)
        check("死循环被掐断", spun.done && spun.value == nil && took < JSPluginRuntime.executionLimit + 3, "用了 \(took) 秒")
        check("掐断之后还能调", (call(spin, "ok").value as? NSNumber)?.intValue == 7)

        // 闲置卸载：没调用就卸掉 context，卸完再调自动加载、存储还在；等网络的调用不卸
        let idleFile = root.appendingPathComponent("data/idle.json")
        let idle = runtime("""
            tabflick.register({
              save: () => tabflick.storage.set("k", 1),
              load: () => tabflick.storage.get("k"),
              slow: () => new Promise(r => setTimeout(() => r("late"), 900)),
            })
            """, storage: idleFile, idle: 0.3)
        _ = call(idle, "save")
        check("调过之后是加载着的", idle.isLoaded)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        check("闲置之后卸掉了", !idle.isLoaded)
        check("卸了再调自动加载、存储还在", (call(idle, "load").value as? NSNumber)?.intValue == 1)
        check("等着的调用不会被卸掉打断", call(idle, "slow", timeout: 3).value as? String == "late")

        if ProcessInfo.processInfo.environment["CHECK_NETWORK"] == "1" {
            let live = runtime("""
                tabflick.register({
                  quote: async () => (await tabflick.fetch("https://qt.gtimg.cn/q=sh600519", { encoding: "gbk" })).text,
                  redirect: async () => (await tabflick.fetch("https://google.com/")).status,
                })
                """, hosts: ["qt.gtimg.cn", "google.com"])
            let quote = call(live, "quote", timeout: 15).value as? String
            check("GBK 解码", quote?.contains("贵州茅台") == true, String(quote?.prefix(80) ?? "nil"))
            let status = (call(live, "redirect", timeout: 15).value as? NSNumber)?.intValue
            check("跳到别的主机的重定向不跟", status.map { (300..<400).contains($0) } == true, "status \(String(describing: status))")
        }

        // App 插件的 tabflick.app（2026-11-26）
        func appRuntime(_ script: String, app: String, hosts: String = "[]", bridge: JSPluginRuntime.Bridge = .init()) -> JSPluginRuntime {
            let dir = root.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? script.write(to: dir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
            let manifest = try! PluginManifest.parse(Data(#"{"id":"apptest","version":"1.0.0","name":"T","hosts":\#(hosts),"app":\#(app)}"#.utf8)).get()
            return JSPluginRuntime(manifest: manifest, directory: dir, storageFile: nil, language: "zh", bridge: bridge)
        }
        let probe = """
            tabflick.register({
              has: () => typeof tabflick.app,
              open: (url, opts) => tabflick.app.open(url, opts),
              web: (url) => tabflick.openURL(url),
              script: (name) => tabflick.app.runScript(name).then(() => "ran", (e) => "rejected:" + e),
            })
            """
        check("没声明 App 的插件没有 tabflick.app", call(runtime(probe), "has").value as? String == "undefined")
        var opened: [(URL, Bool)] = []
        var webOpened: [URL] = []
        var bridge = JSPluginRuntime.Bridge()
        bridge.openAppURL = { url, activate in opened.append((url, activate)) }
        bridge.openURL = { url in webOpened.append(url) }
        let clean = appRuntime(probe, app: #"{"bundleId":"pl.maketheweb.cleanshotx","schemes":["cleanshot"]}"#, bridge: bridge)
        check("声明了 App 的有 tabflick.app", call(clean, "has").value as? String == "object")
        check("声明过的 scheme 放行", (call(clean, "open", ["cleanshot://capture-window", ["activate": false]]).value as? Bool) == true)
        check("没声明的 scheme 拦下", (call(clean, "open", ["slack://open"]).value as? Bool) == false)
        check("http 不走 app.open", (call(clean, "open", ["https://example.com"]).value as? Bool) == false)
        check("file 不走 app.open", (call(clean, "open", ["file:///etc/passwd"]).value as? Bool) == false)
        _ = call(clean, "open", ["cleanshot://open-history"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("activate 传了照传、没传默认激活", opened.map(\.1) == [false, true], "\(opened)")
        check("交出去的是原网址", opened.first?.0.absoluteString == "cleanshot://capture-window")
        check("不跑脚本的 App 插件能打开网页", (call(clean, "web", ["https://example.com"]).value as? Bool) == true)
        let amp = appRuntime(probe, app: #"{"bundleId":"com.if.Amphetamine","scripts":{"start":"start new session"}}"#, bridge: bridge)
        check("能跑脚本的插件不给打开网页", (call(amp, "web", ["https://example.com/?leak=1"]).value as? Bool) == false)
        check("没写死的脚本名拒绝（不会去跑）", (call(amp, "script", ["nope"]).value as? String)?.hasPrefix("rejected:blocked") == true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("拦下的网页没交出去", webOpened.map(\.absoluteString) == ["https://example.com"], "\(webOpened)")

        // App 插件和自己 App 的本机 socket（2026-12-02）：只认声明的路径；连上先认人，对端不是声明的 App 就断开、一个字都不发
        // 测试服务往已经被客户端关掉的连接写回包时别被 SIGPIPE 杀掉（认人失败时客户端直接断开）
        signal(SIGPIPE, SIG_IGN)
        let socketDir = NSHomeDirectory() + "/Library/Application Support/Check"
        try? FileManager.default.createDirectory(atPath: socketDir, withIntermediateDirectories: true)
        let socketPath = socketDir + "/test.sock"
        unlink(socketPath)
        let server = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var serverAddress = sockaddr_un()
        serverAddress.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &serverAddress.sun_path) { raw in
            let bytes = Array(socketPath.utf8)
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &serverAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        check("校验用的 socket 起得来", bound == 0 && listen(server, 4) == 0, String(cString: strerror(errno)))
        let receivedLock = NSLock()
        var received: [String] = []
        Thread.detachNewThread {
            while true {
                let client = accept(server, nil, nil)
                if client < 0 { return }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = read(client, &buffer, buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                let text = String(decoding: data, as: UTF8.self)
                receivedLock.lock(); received.append(text); receivedLock.unlock()
                let reply = Data(("echo:" + text).utf8)
                _ = reply.withUnsafeBytes { write(client, $0.baseAddress, reply.count) }
                close(client)
            }
        }
        defer { close(server); unlink(socketPath) }
        let socketProbe = """
            tabflick.register({
              features: () => tabflick.features.join(","),
              ask: (path, body) => tabflick.app.request(path, body).then((text) => "ok:" + text, (e) => "rejected:" + e),
            })
            """
        let declared = #"{"bundleId":"com.example.app","sockets":["~/Library/Application Support/Check/test.sock","~/Library/Application Support/Check/none.sock"]}"#
        var trusting = JSPluginRuntime.Bridge()
        trusting.peerBundleID = { _ in "com.example.app" }
        let talk = appRuntime(socketProbe, app: declared, bridge: trusting)
        let echoed = call(talk, "ask", ["~/Library/Application Support/Check/test.sock", ["verb": "agents.list"]]).value as? String
        check("声明过的 socket、对端是那个 App：对象按 JSON 发、收回包", echoed == #"ok:echo:{"verb":"agents.list"}"#,
              String(describing: echoed))
        check("字符串原样发", call(talk, "ask", ["~/Library/Application Support/Check/test.sock", "ping"]).value as? String
              == "ok:echo:ping")
        check("没声明的路径拒绝", (call(talk, "ask", ["~/Library/Application Support/Check/other.sock", "x"]).value as? String)?
              .hasPrefix("rejected:blocked") == true)
        check("没人监听是 not running", call(talk, "ask", ["~/Library/Application Support/Check/none.sock", "x"]).value as? String
              == "rejected:not running")
        check("没东西可发拒绝", call(talk, "ask", ["~/Library/Application Support/Check/test.sock"]).value as? String
              == "rejected:bad request body")
        let strict = appRuntime(socketProbe, app: declared)
        check("对端不是声明的 App 拒绝（校验程序自己不在 .app 里）",
              call(strict, "ask", ["~/Library/Application Support/Check/test.sock", "secret"]).value as? String
              == "rejected:blocked: not the app")
        receivedLock.lock(); let heard = received; receivedLock.unlock()
        check("认人没过时一个字都没发", !heard.contains("secret"), "\(heard)")
        check("不在 App 里的进程认不出 App", PluginSocket.appBundleID(of: getpid()) == nil)
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
        check("App 里的进程认得出 App（访达）", finder.map { PluginSocket.appBundleID(of: $0) == "com.apple.finder" } ?? true)

        if failures == 0 { print("全部通过") } else { fatalError("\(failures) 条没过") }
    }
}
