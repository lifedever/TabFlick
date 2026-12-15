import AppKit
import SwiftUI

// 插件「在终端里执行命令」（`tabflick.terminal.run`，2026-12-15，Claude Code 插件继续会话用）交给哪个 App、怎么交。
//
// 命令已经由 `PluginTerminalCommand.request` 拼好、核对、加好引号，这里只管送进用户在设置里选的那个终端。
// 和「打开方式」那份终端名单是两套逻辑（用户定的）：那边只打开目录，这边要把一行命令**敲进终端里的交互式 shell**
// —— 不能让终端直接 exec 程序，用户的 `claude` 可能是 zsh 里定义的函数（本机就包了一层 claude-guard），直接 exec 会绕过去。
//
// 每家的做法（2026-12-15 本机实测）：
// - 终端 / iTerm：AppleScript 新开窗口，把这一行敲进去（`do script` / `write text`）
// - Ghostty（带 AppleScript 字典的版本，1.4 有）：新窗口，指定工作目录 + 启动后自动输入这一行
// - Muxy / Muxy Beta：App 包里自带的命令行 `muxy session create <项目> --directory … -- <命令>` 建终端（命令敲进 shell 再回车），
//   再打开 `session link` 给的链接切过去。不在 Muxy 终端里调用时必须指定项目：挑包含这个目录、路径最长的，挑不到用主目录项目
// - 其他 App（用户自己选的）：用它打开目录，命令拷到剪贴板，toast 提示粘贴 —— 任意 App 没有办法让它执行一行命令
//
// 新窗口一律新开，不往已有窗口里敲：已有窗口里可能正跑着别的程序（vim、另一个 claude），敲进去就是给它打字。
// 代价是终端没在运行时，它启动自带的那个窗口也会在。

enum TerminalKind: String {
    case terminal, iterm, ghostty, muxy
}

/// 设置里的一个选项。`id` 是存盘的值：认得的终端存 bundle id，用户自己选的 App 存 .app 的路径。
struct TerminalOption: Identifiable, Equatable {
    let id: String
    /// nil = 用户自己选的其他 App
    let kind: TerminalKind?
    let url: URL
    let name: String
}

@MainActor
final class TerminalPreference: ObservableObject {
    static let shared = TerminalPreference()
    static let defaultsKey = "pluginTerminalApp"
    static let defaultBundleID = "com.apple.Terminal"

    /// 认得的终端：bundle id 点名（同「打开方式」那份名单的道理：是不是终端没有 API 可查）。顺序就是设置里的顺序
    static let known: [(bundleID: String, kind: TerminalKind)] = [
        ("com.apple.Terminal", .terminal),
        ("com.googlecode.iterm2", .iterm),
        ("com.mitchellh.ghostty", .ghostty),
        ("com.muxy.app", .muxy),
        ("com.muxy-beta.app", .muxy),
    ]

    @Published private(set) var selection: String

    /// 现在选的终端叫什么。插件队列上要读（`tabflick.terminal.appName()`），所以另存一份带锁的
    nonisolated static var currentName: String {
        nameLock.lock()
        defer { nameLock.unlock() }
        return cachedName
    }
    nonisolated(unsafe) private static var cachedName = "Terminal"
    nonisolated private static let nameLock = NSLock()

    private init() {
        selection = UserDefaults.standard.string(forKey: Self.defaultsKey) ?? Self.defaultBundleID
        publishName()
    }

    /// 装着的认得的终端，加上用户选过的其他 App（还在的话）。
    var options: [TerminalOption] {
        var out = Self.known.compactMap { entry -> TerminalOption? in
            guard let url = PluginAppSupport.appURL(entry.bundleID) else { return nil }
            return TerminalOption(id: entry.bundleID, kind: entry.kind, url: url, name: Self.displayName(url))
        }
        if let custom = customOption, !out.contains(where: { $0.url.standardizedFileURL == custom.url.standardizedFileURL }) {
            out.append(custom)
        }
        return out
    }

    /// 用户选过的其他 App（存的是路径）
    private var customOption: TerminalOption? {
        guard selection.hasPrefix("/"), FileManager.default.fileExists(atPath: selection) else { return nil }
        let url = URL(fileURLWithPath: selection)
        // 选的其实是认得的终端（从「其他 App…」里选了 iTerm），按认得的那家做
        let bundleID = Bundle(url: url)?.bundleIdentifier
        let kind = Self.known.first { $0.bundleID == bundleID }?.kind
        return TerminalOption(id: selection, kind: kind, url: url, name: Self.displayName(url))
    }

    /// 现在用哪个：选的不在了（卸了）退回系统自带的终端。
    var current: TerminalOption {
        if let option = options.first(where: { $0.id == selection }) { return option }
        let url = PluginAppSupport.appURL(Self.defaultBundleID)
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        return TerminalOption(id: Self.defaultBundleID, kind: .terminal, url: url, name: Self.displayName(url))
    }

    func select(_ id: String) {
        selection = id
        UserDefaults.standard.set(id, forKey: Self.defaultsKey)
        publishName()
    }

    /// 「其他 App…」：选一个 .app。选的是认得的终端就直接存它的 bundle id（设置里显示成那一项，不另起一行）。
    func chooseOther() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else {
            objectWillChange.send()   // 下拉框回到原来那一项
            return
        }
        if let bundleID = Bundle(url: url)?.bundleIdentifier, Self.known.contains(where: { $0.bundleID == bundleID }),
           PluginAppSupport.appURL(bundleID) != nil {
            select(bundleID)
        } else {
            select(url.standardizedFileURL.path)
        }
    }

    private func publishName() {
        let name = current.name
        Self.nameLock.lock()
        Self.cachedName = name
        Self.nameLock.unlock()
    }

    static func displayName(_ url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

@MainActor
enum TerminalLauncher {
    static func run(_ request: PluginTerminalRequest) {
        let option = TerminalPreference.shared.current
        log("🖥 terminal: \(option.kind?.rawValue ?? "other app")")
        switch option.kind {
        case .terminal:
            runScript(terminalScript, arguments: [request.line], option: option)
        case .iterm:
            runScript(itermScript, arguments: [request.line], option: option)
        case .ghostty where hasScripting(option.url):
            runScript(ghosttyScript, arguments: [request.directory ?? "", request.command], option: option)
        case .muxy:
            runInMuxy(request, option: option)
        default:
            openOther(request, option: option)
        }
    }

    /// App 带 AppleScript 字典才走脚本（Ghostty 旧版本没有）。
    private static func hasScripting(_ url: URL) -> Bool {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) as? [String: Any] else { return false }
        return info["OSAScriptingDefinition"] != nil
    }

    // MARK: AppleScript

    // 命令走 argv 传进去（`on run argv`），不拼进脚本源码：路径里有引号、反斜杠都不用操心转义。
    // `it is running` 不会把 App 拉起来；没运行时 `activate` 拉起来再开窗口。

    private static let terminalScript = """
        on run argv
            tell application id "com.apple.Terminal"
                activate
                do script (item 1 of argv)
                activate
            end tell
        end run
        """

    private static let itermScript = """
        on run argv
            tell application id "com.googlecode.iterm2"
                activate
                set theWindow to (create window with default profile)
                tell current session of theWindow to write text (item 1 of argv)
                activate
            end tell
        end run
        """

    private static let ghosttyScript = """
        on run argv
            tell application id "com.mitchellh.ghostty"
                activate
                set theConfig to new surface configuration
                if (item 1 of argv) is not "" then set initial working directory of theConfig to (item 1 of argv)
                set initial input of theConfig to (item 2 of argv) & linefeed
                new window with configuration theConfig
                activate
            end tell
        end run
        """

    private static func runScript(_ source: String, arguments: [String], option: TerminalOption) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = run("/usr/bin/osascript", source.components(separatedBy: "\n").flatMap { ["-e", $0] } + arguments)
            log("🖥 terminal script → exit \(result.status)\(result.error.isEmpty ? "" : ", \(result.error.prefix(160))")")
            guard result.status != 0 else { return }
            Task { @MainActor in
                if result.error.contains("-1743") {
                    Toast.show(L10n.t("没能在 \(option.name) 里打开", "Couldn't open in \(option.name)"),
                               detail: L10n.t("系统设置 → 隐私与安全性 → 自动化里允许 TabFlick 控制「\(option.name)」。",
                                              "Allow TabFlick to control \(option.name) in System Settings → Privacy & Security → Automation."),
                               kind: .failure)
                } else {
                    Toast.show(L10n.t("没能在 \(option.name) 里打开", "Couldn't open in \(option.name)"),
                               detail: firstLine(result.error), kind: .failure)
                }
            }
        }
    }

    // MARK: Muxy

    private static func runInMuxy(_ request: PluginTerminalRequest, option: TerminalOption) {
        let cli = option.url.appendingPathComponent("Contents/MacOS/muxy").path
        guard FileManager.default.isExecutableFile(atPath: cli) else {
            openOther(request, option: option)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = muxySession(cli: cli, request: request, appURL: option.url)
            Task { @MainActor in
                switch outcome {
                case .success(let link):
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    NSWorkspace.shared.open([link], withApplicationAt: option.url, configuration: configuration) { _, error in
                        guard let error else { return }
                        log("🖥 muxy link failed: \(error.localizedDescription)")
                    }
                case .failure(let failure):
                    let reason = failure.reason
                    log("🖥 muxy failed: \(reason.prefix(160))")
                    Toast.show(L10n.t("没能在 \(option.name) 里打开", "Couldn't open in \(option.name)"),
                               detail: firstLine(reason), kind: .failure)
                }
            }
        }
    }

    private struct MuxyFailure: Error { let reason: String }

    /// 建终端、拿链接。Muxy 没开着时命令行连不上，先把 App 拉起来再试一次。
    nonisolated private static func muxySession(cli: String, request: PluginTerminalRequest, appURL: URL) -> Result<URL, MuxyFailure> {
        var outcome = muxyCreate(cli: cli, request: request)
        if case .failure = outcome {
            let launched = DispatchSemaphore(value: 0)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in launched.signal() }
            _ = launched.wait(timeout: .now() + 10)
            Thread.sleep(forTimeInterval: 1.5)
            outcome = muxyCreate(cli: cli, request: request)
        }
        switch outcome {
        case .failure(let failure): return .failure(failure)
        case .success(let session):
            let link = run(cli, ["session", "link", session])
            let text = link.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard link.status == 0, let url = URL(string: text), url.scheme?.hasPrefix("muxy") == true else {
                return .failure(MuxyFailure(reason: link.error.isEmpty ? "muxy session link failed" : link.error))
            }
            return .success(url)
        }
    }

    nonisolated private static func muxyCreate(cli: String, request: PluginTerminalRequest) -> Result<String, MuxyFailure> {
        let list = run(cli, ["project", "list", "--json"])
        guard list.status == 0, let data = list.output.data(using: .utf8),
              let projects = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return .failure(MuxyFailure(reason: list.error.isEmpty ? "muxy project list failed" : list.error))
        }
        let entries = projects.compactMap { p -> MuxyProjects.Project? in
            guard let id = p["id"] as? String, let dir = p["directory"] as? String else { return nil }
            return MuxyProjects.Project(id: id, directory: dir, isHome: (p["home"] as? Bool) == true)
        }
        guard let project = MuxyProjects.pick(entries, for: request.directory) else {
            return .failure(MuxyFailure(reason: "no Muxy project"))
        }
        var arguments = ["session", "create", project]
        if let dir = request.directory { arguments += ["--directory", dir] }
        // 命令整段当一个参数：Muxy 把 -- 后面的词用空格连起来原样敲进 shell，引号已经加好了
        arguments += ["--json", "--", request.command]
        let created = run(cli, arguments)
        guard created.status == 0, let data = created.output.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["id"] as? String, !id.isEmpty, id.allSatisfy(\.isNumber) else {
            return .failure(MuxyFailure(reason: created.error.isEmpty ? "muxy session create failed" : created.error))
        }
        return .success(id)
    }

    // MARK: 其他 App

    /// 任意 App 没法让它执行命令：用它打开目录，命令拷到剪贴板，toast 提示粘贴。
    private static func openOther(_ request: PluginTerminalRequest, option: TerminalOption) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(request.line, forType: .string)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let done: (NSRunningApplication?, Error?) -> Void = { _, error in
            Task { @MainActor in
                if let error {
                    log("🖥 open in other app failed: \(error.localizedDescription)")
                    Toast.show(L10n.t("没能在 \(option.name) 里打开", "Couldn't open in \(option.name)"),
                               detail: L10n.t("命令已拷贝。", "The command is copied."), kind: .failure)
                } else {
                    Toast.show(L10n.t("已拷贝命令", "Command copied"),
                               detail: L10n.t("在 \(option.name) 里粘贴后回车。", "Paste it in \(option.name) and press Return."),
                               kind: .info)
                }
            }
        }
        if let dir = request.directory {
            NSWorkspace.shared.open([URL(fileURLWithPath: dir, isDirectory: true)], withApplicationAt: option.url,
                                    configuration: configuration, completionHandler: done)
        } else {
            NSWorkspace.shared.openApplication(at: option.url, configuration: configuration, completionHandler: done)
        }
    }

    // MARK: 子进程

    /// 跑一个子进程，收输出。环境去掉 Muxy 自己的变量（TabFlick 启动时已经摘过，这里再保险一次：
    /// 带着它们 Muxy 会以为是在某个 Muxy 终端里调的）。一分钟掐断（第一次弹「自动化」授权框，用户要想一会儿）。
    nonisolated private static func run(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("MUXY_") }
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: watchdog)
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        let text = { (data: Data) in String(String(decoding: data, as: UTF8.self).prefix(20_000)) }
        return (process.terminationStatus, text(out), text(err).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    nonisolated private static func firstLine(_ text: String) -> String {
        String((text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text).prefix(200))
    }
}

// MARK: - 设置页

/// 插件页里「终端」那一段：声明了 `terminal` 的插件才有。选项存一份，所有用到终端的插件共用。
struct TerminalPickerSection: View {
    @ObservedObject private var preference = TerminalPreference.shared
    private static let chooseTag = "__choose_other__"

    var body: some View {
        Section {
            Picker(L10n.t("终端", "Terminal"), selection: Binding(
                get: { preference.current.id },
                set: { value in
                    if value == Self.chooseTag {
                        // 等下拉框收起再弹选择框，否则下拉框的菜单还挂着
                        DispatchQueue.main.async { preference.chooseOther() }
                    } else {
                        preference.select(value)
                    }
                })) {
                ForEach(preference.options) { option in
                    Label {
                        Text(option.name)
                    } icon: {
                        Image(nsImage: Self.icon(option.url))
                    }
                    .tag(option.id)
                }
                Divider()
                Text(L10n.t("其他 App…", "Other App…")).tag(Self.chooseTag)
            }
        } footer: {
            Text(L10n.t("回车时新开一个窗口执行命令。其他 App 打开对应的目录，命令拷到剪贴板。用到终端的插件都用这一项。",
                        "Press Return to run the command in a new window. Other apps open the folder and the command is copied to the clipboard. Every plugin that uses a terminal shares this setting."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private static func icon(_ url: URL) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: 16, height: 16)
        return image
    }
}
