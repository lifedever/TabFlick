import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - 行与选中结果

/// 面板列表里的一行。三种来源混排在同一张列表里，游标和 ⌘ 数字按屏上顺序连续编号。
/// 列表的一段：「全部」里每种内容一段、带分组头（吸顶）；其他模式整张表一段、不带头。
struct SearchSection {
    let id: String
    let title: String?
    let range: Range<Int>
    /// 截断后没显示的条数（分组头右边写「还有 N 条」）。
    var hidden = 0
    /// 只知道还有、不知道几条（历史记录：扩展只回前 20 条），头上写「更多」。
    var moreUnknown = false
    /// 截断了且对应模式开着：Tab 跳过去看全部（头上画 ⇥）。
    var jump: SearchMode?
}

/// 「全部」里一段装的是什么：决定分组头的名字，以及截断后 Tab 跳去哪个模式。
enum SearchSectionKind: String {
    case calc, top, ops, apps, plugins, folders, tabs, closed, bookmarks, history, search, recent, suggested

    /// 分组头写什么。计算结果那一段没有头：它本身就是一眼看得出的答案（示意图 C）。
    var title: String? {
        switch self {
        case .calc:      return nil
        case .recent:    return L10n.t("最近使用", "Recent")
        case .suggested: return L10n.t("推荐", "Suggestions")
        case .top:       return L10n.t("最佳匹配", "Top Hit")
        case .ops:       return L10n.t("操作", "Actions")
        case .apps:      return L10n.t("应用", "Apps")
        // 插件给的（窗口命令、结束进程、股票…、App 命令）单独一段，和设置里的「插件」对上：混在「应用」下面
        // 看着就是 App（用户 2026-11-23 截图）。面板里不再有「命令」这个说法
        case .plugins:   return L10n.t("插件", "Plugins")
        case .folders:   return L10n.t("文件夹", "Folders")
        case .tabs:      return L10n.t("浏览器标签", "Browser tabs")
        case .closed:    return L10n.t("最近关闭", "Recently closed")
        case .bookmarks: return L10n.t("浏览器书签", "Browser bookmarks")
        case .history:   return L10n.t("历史记录", "History")
        case .search:    return L10n.t("搜索", "Search")
        }
    }

    var mode: SearchMode? {
        switch self {
        case .calc, .top, .ops, .recent, .suggested, .plugins: return nil
        case .search:    return .actions
        case .apps:      return .apps
        case .folders:   return .folders
        case .tabs:      return .tabs
        case .closed:    return .closed
        case .bookmarks: return .bookmarks
        case .history:   return .history
        }
    }

    /// 「全部」没输入时按设置列的那种内容。
    init?(content: SearchMode) {
        switch content {
        case .tabs:      self = .tabs
        case .history:   self = .history
        case .bookmarks: self = .bookmarks
        case .closed:    self = .closed
        case .folders:   self = .folders
        case .apps:      self = .apps
        case .all, .actions: return nil
        }
    }
}

enum SearchRow: Identifiable {
    /// 活着的标签（切换）
    case tab(SwitcherItem)
    /// 已关闭的标签（找回，新标签打开）
    case closed(ClosedTab)
    /// 查询本身像个网址：into 为 nil 新标签打开，否则在那个标签（当前标签）里打开
    case url(String, into: SwitcherItem?)
    /// 书签（新标签打开）
    case bookmark(BookmarkInfo)
    /// 浏览器历史（新标签打开）
    case history(HistoryInfo)
    /// 按 Tab 切出来的「操作」（对当前输入做点什么）
    case action(SearchAction)
    /// 收藏的文件夹（回车用上次的方式打开，⌘↩ 选打开方式）
    case folder(FavoriteFolder)
    /// 直接输入的文件或目录，回车使用系统默认打开方式，不套用收藏的偏好。
    case path(SearchPath)
    /// 某个文件夹的一种打开方式（⌘↩ 展开后的列表）
    case opener(OpenerApp, FavoriteFolder)
    /// 已安装的 App（回车启动）
    case app(AppEntry)
    /// ⌘↩ 展开的「操作」里的一项：对 target 那一行做什么
    indirect case command(RowCommand, SearchRow)
    /// ⌘↩ 展开的「用 X 打开」：网页类的 target 换个浏览器打开
    indirect case openWith(WebOpener, SearchRow)
    /// 访达里选中的项目：「打开方式…」命令展开后的对象（只当二级的 target，不进主列表）
    case selection(FileSelection)
    /// 能打开访达选中项目的一个 App（「打开方式…」展开后的列表）
    case selectionOpener(OpenerApp, FileSelection)
    /// 内置命令（`AppCommands`）：有输入且命中时列在「插件」段，App 的 ⌘↩ 里也有。
    /// App 为 nil 是系统命令（锁屏），一级里列在「插件」段（「打开方式…」在「操作」段）
    case appCommand(AppCommand, AppEntry?)
    /// 某个 App 里一个具体的窗口（微信的小程序、单独弹出的聊天窗口），回车直接跳过去
    case window(AppWindow)
    /// 「结束进程…」展开后的一行：一个 App（连同它包里的进程）或一个单独的进程
    case process(ProcessItem)
    /// 输入是一道算式时的结果（`Calculator`），回车拷贝。pasteInto 是打开面板前在用的 App 名
    ///（⌘↩ 里「粘贴到 X」），前台是 TabFlick 自己时 nil
    case calculation(Calculation, pasteInto: String?)
    /// 插件列表（股票…）里的一行：插件给描述，回车做它的第一个动作
    case pluginItem(PluginRow)
    /// 插件列表一行的 ⌘↩ 里的一个动作
    case pluginAction(PluginRowAction, PluginRow)
    /// 「最近文件…」展开后的一行：30 天内打开过的一个文件（`RecentFiles`），回车用默认的 App 打开
    case file(RecentFile)

    var id: String {
        switch self {
        case .tab(let item):     return item.id
        case .closed(let entry): return "closed#\(entry.id)"
        case .url(let url, let into): return (into == nil ? "url#" : "url-here#") + url
        case .bookmark(let bm):  return "bm#\(bm.path)#\(bm.url)"
        case .history(let h):    return "history#\(h.url)"
        case .action(let a):     return "action#\(a.id)"
        case .folder(let f):     return "folder#\(f.path)"
        case .opener(let o, let f): return "opener#\(o.id)#\(f.path)"
        case .app(let a):        return "app#\(a.path)"
        // 用 rawValue 拼：第一版给 RowCommand 写了 description = String(reflecting: self)，
        // 而 String(reflecting:) 会回头调 description —— 无限递归，打开面板画第一行操作就栈溢出崩溃
        case .command(let c, let target): return "cmd#\(c.rawValue)#\(target.id)"
        case .openWith(let o, let target): return "openwith#\(o.bundleID)#\(target.id)"
        case .selection(let s):  return "selection#\(s.id)"
        case .selectionOpener(let o, let s): return "selopener#\(o.id)#\(s.id)"
        case .appCommand(let c, _): return "appcmd#\(c.id)"
        case .window(let w):     return w.id
        case .process(let p):    return p.id
        // 一张表里最多一行；不带算式，打字时游标留在它上面
        case .calculation:       return "calc"
        case .pluginItem(let r): return "plugin#\(r.pluginID)#\(r.id)"
        case .pluginAction(let a, let r): return "pluginact#\(a.id)#\(r.pluginID)#\(r.id)"
        case .file(let f):       return "file#" + f.path
        case .path(let f):       return "path#" + f.path
        }
    }

    /// 图标缓存的键。活标签 / 已关闭用扩展给的 favIconUrl；书签 / 历史没有，按域名
    /// 用 `site:<host>` 当键，缺的由 helper 去问扩展（Chrome 的 _favicon 接口）。
    var favIconUrl: String {
        switch self {
        case .tab(let item):     return item.tab.favIconUrl
        case .closed(let entry): return entry.favIconUrl
        case .bookmark(let bm):  return Self.siteKey(bm.url)
        case .history(let h):    return Self.siteKey(h.url)
        case .url(let url, _):   return Self.siteKey(url)
        case .action(.siteSearch(let site, _)): return "site:" + site.host
        case .folder(let f):     return "file:" + f.path
        case .path(let f):       return "file:" + f.path
        case .opener(let o, _):  return "file:" + o.path
        case .openWith(let o, _): return "file:" + o.path
        case .selection(let s):  return s.paths.first.map { "file:" + $0 } ?? ""
        case .selectionOpener(let o, _): return "file:" + o.path
        case .app(let a):        return "file:" + a.path
        // 命令用它那个 App 的图标（Raycast 的做法）：一眼看出是谁的命令
        case .appCommand(_, let a): return a.map { "file:" + $0.path } ?? ""
        case .window(let w):     return "file:" + w.iconPath
        // App 画 App 图标；单独的进程都是访达里那个黑色的 exec，共用一个键 —— 按各自路径取的话，
        // 几百个进程第一次画就是几百次同步的图标查询，压在主线程上
        case .process(let p):    return p.isApp ? "file:" + p.path : "file:/bin/sh"
        case .calculation:       return "file:" + kCalculatorAppPath
        // 最近文件按类型取图标，不碰文件本身（文稿、下载受隐私保护，读它可能弹授权框，见 RecentFiles.swift）
        case .file(let f):       return "type:" + f.contentType
        case .command(.primary, let target): return target.favIconUrl
        case .pluginItem(let r): return r.appPath.map { "file:" + $0 } ?? ""
        case .action, .command, .pluginAction: return ""
        }
    }

    /// 需要向扩展要图标时用的页面地址（书签 / 历史 / 网址直达 / 站内搜索）。
    var faviconPageURL: String? {
        switch self {
        case .bookmark(let bm): return bm.url
        case .history(let h):   return h.url
        case .url(let url, _):  return url
        case .action(.siteSearch(let site, _)): return "https://" + site.host + "/"
        case .command(.primary, let target): return target.faviconPageURL
        default:                return nil
        }
    }

    static func siteKey(_ url: String) -> String {
        guard let host = URL(string: url)?.host, !host.isEmpty else { return "" }
        return "site:" + host
    }

    /// 行上显示的标题。书签 / 历史的标题偶尔带没解码的 HTML 实体，这里一并解掉。
    var displayTitle: String {
        switch self {
        case .tab(let item):     return item.tab.title.isEmpty ? item.tab.url : Self.decodeEntities(item.tab.title)
        case .closed(let entry): return entry.title.isEmpty ? entry.url : Self.decodeEntities(entry.title)
        case .url(_, nil):       return L10n.t("在新标签打开", "Open in new tab")
        case .url:               return L10n.t("在当前标签打开", "Open in current tab")
        case .bookmark(let bm):  return bm.title.isEmpty ? bm.url : Self.decodeEntities(bm.title)
        case .history(let h):    return h.title.isEmpty ? h.url : Self.decodeEntities(h.title)
        case .action(let a):     return a.title
        case .folder(let f):     return f.name
        case .opener(let o, _):  return o.name
        case .app(let a):        return a.name
        case .command(let c, let target): return c.title(for: target)
        case .openWith(let o, _): return L10n.t("用 \(o.name) 打开", "Open with \(o.name)")
        case .selection(let s):  return s.name
        case .selectionOpener(let o, _): return o.name
        case .appCommand(let c, _): return c.title
        case .window(let w):     return w.title
        case .process(let p):    return p.name
        case .calculation(let c, _): return c.display
        case .pluginItem(let r): return r.title
        case .pluginAction(let a, _): return a.title
        case .file(let f):       return f.name
        case .path(let f):       return f.name
        }
    }

    /// 只解常见那几个实体，不走 NSAttributedString 的 HTML 解析（那个要起 WebKit，太重）。
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text
        for (entity, char) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                               ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"), ("&nbsp;", " ")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out
    }

    /// 回车会做的事（底部操作栏右边那句）。文件夹要知道默认打开方式。
    func enterTitle(defaultOpener: OpenerApp?) -> String {
        switch self {
        case .tab:               return L10n.t("切换到标签", "Switch to tab")
        case .closed:            return L10n.t("重新打开", "Reopen")
        case .url(_, nil), .bookmark, .history: return L10n.t("在新标签打开", "Open in new tab")
        case .url:               return L10n.t("在当前标签打开", "Open in current tab")
        case .action(let a):     return a.title   // 「搜索“xx”」；不借模式名那个「搜索」的键，西法德译的是名词
        case .folder:            return defaultOpener.map { L10n.t("用 \($0.name) 打开", "Open with \($0.name)") }
                                     ?? L10n.t("打开", "Open")
        case .opener(let o, _):  return L10n.t("用 \(o.name) 打开", "Open with \(o.name)")
        case .app:               return L10n.t("打开应用", "Open application")
        case .command(let c, let target): return c.title(for: target)
        case .openWith(let o, _): return L10n.t("用 \(o.name) 打开", "Open with \(o.name)")
        case .selectionOpener(let o, _): return L10n.t("用 \(o.name) 打开", "Open with \(o.name)")
        case .selection:         return L10n.t("打开", "Open")
        case .appCommand(let c, _): return c.title
        case .window:            return L10n.t("切换到窗口", "Switch to window")
        case .process(let p):    return p.isApp ? L10n.t("退出", "Quit") : L10n.t("结束", "Kill")
        case .calculation:       return L10n.t("拷贝结果", "Copy result")
        case .pluginItem(let r): return r.actions.first?.title ?? L10n.t("打开", "Open")
        case .pluginAction(let a, _): return a.title
        case .file, .path:       return L10n.t("打开", "Open")
        }
    }

    /// 记忆里按什么认这一行（和 `SearchCandidate.identity` 同一个口径）：网页是网址，
    /// 文件夹 / App 是路径。搜索、站内搜索这类一次性操作不记。
    var memoryIdentity: String? {
        switch self {
        case .tab(let item):     return item.tab.url
        case .closed(let entry): return entry.url
        case .bookmark(let bm):  return bm.url
        case .history(let h):    return h.url
        case .url(let url, _):   return url
        case .folder(let f):     return f.path
        case .opener(_, let f):  return f.path
        case .app(let a):        return a.path
        // 记下「amp 选了结束会话」：常用的那条在它的 App 下面排前面
        case .appCommand(let c, _): return "appcmd:" + c.id
        case .window(let w):     return w.id
        // 换个浏览器打开也是「这个输入要的就是这一页」
        case .command(.primary, let target), .openWith(_, let target): return target.memoryIdentity
        case .action, .command, .selection, .selectionOpener, .process, .calculation, .pluginItem, .pluginAction, .file, .path: return nil
        }
    }

    /// 首页「推荐」记账用：是哪一类、记什么标题（网页没开着时拿它画行）。窗口（id 跟着窗口标题变）、
    /// 搜索这类一次性操作不记。身份用 `memoryIdentity`。
    var suggestionEntry: (kind: SuggestionStore.Record.Kind, title: String)? {
        switch self {
        case .tab, .closed, .bookmark, .history: return (.web, displayTitle)
        case .url(let url, _):   return (.web, url)
        case .folder(let f), .opener(_, let f): return (.folder, f.name)
        case .app(let a):        return (.app, a.name)
        // 内置命令不进推荐（用户 2026-10-26：命令的权重没那么高，首页三条名额留给「东西」）
        default:                 return nil
        }
    }

    /// 网页类行的地址 / 标题（拷贝用）；本机类行的路径。
    var pageURL: String? {
        switch self {
        case .tab(let item):     return item.tab.url
        case .closed(let entry): return entry.url
        case .bookmark(let bm):  return bm.url
        case .history(let h):    return h.url
        case .url(let url, _):   return url
        default:                 return nil
        }
    }

    var filePath: String? {
        switch self {
        case .folder(let f): return f.path
        case .app(let a):    return a.path
        case .selection(let s): return s.paths.first
        case .process(let p): return p.path
        case .file(let f):   return f.path
        case .path(let f):   return f.path
        default:             return nil
        }
    }

    /// 某个拷贝操作要拷的文字。
    func copyText(for command: RowCommand) -> String? {
        switch command {
        case .copyURL:      return pageURL
        case .copyTitle:    return pageURL == nil ? nil : displayTitle
        case .copyMarkdown: return pageURL.map { TabSearch.markdownLink(title: displayTitle, url: $0) }
        case .copyPath:     return filePath
        case .copyPID:      if case .process(let p) = self { return String(p.pid) } else { return nil }
        case .copyCommandLine:
            if case .process(let p) = self, !p.commandLine.isEmpty { return p.commandLine } else { return nil }
        case .copyResult:   if case .calculation(let c, _) = self { return c.plain } else { return nil }
        case .copyCalculation:
            if case .calculation(let c, _) = self { return c.expression + " = " + c.plain } else { return nil }
        default:            return nil
        }
    }

    /// 归属浏览器的 bundle id（跨浏览器模式行尾画图标用）。
    var browser: String? {
        switch self {
        case .tab(let item):     return item.browser
        case .closed(let entry): return entry.browser
        default:                 return nil
        }
    }
}

/// 输入内容后按 Tab 出来的操作列表。现在只有「搜索」，以后加一条就是加一个 case：
/// 站内搜索模板、翻译、搜历史记录都往这里放。
enum SearchAction {
    /// 用浏览器默认搜索引擎搜这段文字，新标签打开（扩展侧 chrome.search）。
    case webSearch(String)
    /// 站内搜索：把关键词填进模板，新标签打开。
    case siteSearch(SiteSearch, String)

    var id: String {
        switch self {
        case .webSearch(let text):        return "search#\(text)"
        case .siteSearch(let site, let text): return "site#\(site.id)#\(text)"
        }
    }

    var title: String {
        switch self {
        // 「在浏览器搜索」：和下面几行「在 GitHub 搜索」同一个句式（用户 2026-09-27 改的）
        case .webSearch(let text):        return L10n.t("在浏览器搜索“\(text)”", "Search “\(text)” in the browser")
        case .siteSearch(let site, let text): return L10n.t("在 \(site.name) 搜索“\(text)”", "Search \(site.name) for “\(text)”")
        }
    }

    var subtitle: String {
        switch self {
        case .webSearch:            return L10n.t("浏览器默认搜索引擎，新标签打开", "Browser's default search engine, in a new tab")
        case .siteSearch(let site, _): return site.host
        }
    }

    var symbol: String {
        switch self {
        case .webSearch:  return "magnifyingglass"
        case .siteSearch: return "magnifyingglass.circle"
        }
    }
}

/// ⌘↩ 展开的「操作」里的一项（2026-09-27 照 Raycast 加的，快捷键用户定为 ⌘↩）。
/// 搜索 / 网址直达那几行本身就是一次性操作，没有二级（用户定的）。
/// 列表顺序：默认动作 → 拷贝类 → 删除类（标红、垫底，误按 ⌘1 也删不掉东西）。
enum RowCommand: String {
    /// 回车那个默认动作（切换 / 打开 / 重新打开）
    case primary
    case reloadTab
    /// 置顶标签被导到别处后，回到收藏记的原始地址（只在漂离时出现）
    case returnToPinned
    case copyURL, copyTitle, copyMarkdown, copyPath
    case revealInFinder
    /// 访达的「显示简介」窗口（App 的二级菜单，用户 2026-09-28 要的）
    case getInfo
    /// 访达的「显示包内容」（App 的二级菜单，用户 2026-10-19 要的）
    case showPackageContents
    case closeTab
    /// 关掉和它同网址的其余标签（同一个浏览器 / Profile），留下它自己
    case closeDuplicates
    case removeClosed
    case deleteHistory
    case unfavorite
    case quitApp
    /// 进程列表里：App 强制退出（forceTerminate）、单独的进程 SIGKILL。不管是什么都要按两次
    case forceQuit
    case copyPID, copyCommandLine
    /// 计算结果的四条：拷贝结果、拷贝「算式 = 结果」、粘贴到打开面板前在用的 App、输入框换成结果接着算
    case copyResult, copyCalculation, pasteResult, continueCalculation
    /// 最近文件：列表换成能打开它的 App（同访达的「打开方式…」，面板不关）
    case openWithApp
    /// 最近文件：把文件本身放进剪贴板，到访达、聊天窗口里粘贴（照 PasteMemo 的写法）
    case copyFile

    /// 关闭 / 删除类：标红。
    var isDestructive: Bool {
        switch self {
        case .closeTab, .closeDuplicates, .removeClosed, .deleteHistory, .unfavorite, .quitApp, .forceQuit: return true
        default: return false
        }
    }

    /// 执行完不关面板、退回主列表，列表原地收缩（同悬停 ✕ 关标签）——
    /// 清理几条历史 / 关几个标签不用反复开面板。退出 App 例外：关面板，退没退看 Dock。
    /// 「用结果接着算」也不关：接着在输入框里打。
    var staysInPanel: Bool { (isDestructive && self != .quitApp) || self == .continueCalculation }

    func title(for target: SearchRow) -> String {
        switch self {
        case .primary:        return target.enterTitle(defaultOpener: nil)
        case .reloadTab:      return L10n.t("重新加载", "Reload")
        case .returnToPinned: return L10n.t("回到置顶地址", "Return to pinned URL")
        case .copyURL:        return L10n.t("拷贝网址", "Copy URL")
        case .copyTitle:      return L10n.t("拷贝标题", "Copy title")
        case .copyMarkdown:   return L10n.t("拷贝 Markdown 链接", "Copy Markdown link")
        case .copyPath:       return L10n.t("拷贝路径", "Copy path")
        case .revealInFinder: return L10n.t("在访达中显示", "Show in Finder")
        case .getInfo:        return L10n.t("显示简介", "Get Info")
        case .showPackageContents: return L10n.t("显示包内容", "Show Package Contents")
        case .closeTab:       return L10n.t("关闭标签", "Close tab")
        case .closeDuplicates: return L10n.t("关闭其余重复的标签", "Close other duplicate tabs")
        case .removeClosed:   return L10n.t("从最近关闭中移除", "Remove from recently closed")
        case .deleteHistory:  return L10n.t("从历史记录中删除", "Delete from history")
        case .unfavorite:     return L10n.t("取消收藏", "Remove from Favorites")
        case .quitApp:
            if case .app(let a) = target { return L10n.t("退出 \(a.name)", "Quit \(a.name)") }
            return L10n.t("退出", "Quit")
        case .forceQuit:
            if case .process(let p) = target, !p.isApp { return L10n.t("强制结束", "Force Kill") }
            return L10n.t("强制退出", "Force Quit")
        case .copyPID:        return L10n.t("拷贝 PID", "Copy PID")
        case .copyCommandLine: return L10n.t("拷贝命令行", "Copy command line")
        case .copyResult:     return L10n.t("拷贝结果", "Copy result")
        case .pasteResult:
            if case .calculation(_, let app?) = target { return L10n.t("粘贴到 \(app)", "Paste into \(app)") }
            return L10n.t("粘贴", "Paste")
        case .copyCalculation: return L10n.t("拷贝算式和结果", "Copy calculation")
        case .continueCalculation: return L10n.t("用结果接着算", "Continue with result")
        case .openWithApp:    return L10n.t("打开方式…", "Open With…")
        case .copyFile:       return L10n.t("拷贝文件", "Copy file")
        }
    }

    /// 方块里的白色符号（`ActionTile`），所以一律用实心的那一版。
    func symbol(for target: SearchRow) -> String {
        switch self {
        case .primary:
            switch target {
            case .tab:    return "arrow.right.square.fill"
            case .closed: return "arrow.uturn.backward"
            case .app:    return "arrow.up.forward.app.fill"
            default:      return "plus.square.fill.on.square.fill"
            }
        case .reloadTab:      return "arrow.clockwise"
        case .returnToPinned: return "pin.fill"
        // 拷贝类共用一个图标、靠字区分（Raycast / Alfred 都这样）：四个各画各的图，
        // 列表里就是四种形状抢眼，反而看不出它们是一类
        case .copyURL, .copyTitle, .copyMarkdown, .copyPath, .copyPID, .copyCommandLine,
             .copyResult, .copyCalculation, .copyFile: return "doc.on.doc.fill"
        case .pasteResult:    return "doc.on.clipboard.fill"
        case .openWithApp:    return "arrow.up.forward.app.fill"
        case .continueCalculation: return "plus.forwardslash.minus"
        case .revealInFinder: return "folder.fill"
        case .getInfo:        return "info"
        case .showPackageContents: return "shippingbox.fill"
        case .closeTab, .forceQuit: return "xmark"
        case .closeDuplicates: return "square.fill.on.square.fill"
        case .removeClosed, .deleteHistory: return "trash.fill"
        case .unfavorite:     return "star.slash.fill"
        case .quitApp:        return "power"
        }
    }

    /// 方块的颜色：拷贝灰、显示蓝、重新加载绿、置顶 / 收藏橙、删除和退出类红（用户 2026-10-26 选的方案 B）。
    /// 收藏原想用黄，白色符号压在系统黄上浅色模式下几乎看不见，改橙。
    var tint: ActionTint {
        if isDestructive { return .red }
        switch self {
        case .copyURL, .copyTitle, .copyMarkdown, .copyPath, .copyPID, .copyCommandLine,
             .copyResult, .copyCalculation, .copyFile: return .gray
        case .revealInFinder, .getInfo, .showPackageContents: return .blue
        case .reloadTab:      return .green
        case .returnToPinned, .unfavorite: return .orange
        default:              return .gray
        }
    }
}

/// 用户在面板里选定了什么。面板已经关掉、键盘焦点已回到浏览器。
enum SearchPick {
    case tab(SwitcherItem)
    case closed(ClosedTab)
    /// into 为 nil 新标签打开，否则在那个标签里打开
    case url(String, into: SwitcherItem?)
    case bookmark(BookmarkInfo)
    case history(HistoryInfo)
    case action(SearchAction)
    /// 文件夹；opener 为 nil = 用最近用过的方式
    case folder(FavoriteFolder, OpenerApp?)
    /// 用另一个浏览器打开这个网址
    case openWith(String, WebOpener)
    /// 用某个 App 打开访达里选中的项目
    case openSelection(FileSelection, OpenerApp)
    case app(AppEntry)
    case appCommand(AppCommand, AppEntry?)
    case window(AppWindow)
    /// 最近文件或搜索框里输入的路径，由系统打开。
    case file(URL)
}

// MARK: - 视图模型

/// 标签搜索面板的状态。`rows` 是 `all` / `closed` / 查询经 `TabSearch` 过滤后的投影。
@MainActor
final class TabSearchModel: ObservableObject {
    /// 当前浏览器的全部标签，MRU 顺序，index 0 是当前标签。
    @Published private(set) var all: [SwitcherItem] = []
    /// 当前浏览器最近关闭的标签，按关闭时间降序。只在有查询时参与。
    @Published private(set) var closed: [ClosedTab] = []
    /// 当前浏览器的书签。只在有查询时参与。
    @Published private(set) var bookmarks: [BookmarkInfo] = []
    /// 收藏的文件夹（按最近使用排）、打开方式（按最近用过排，第一个是回车默认）、已装 App。
    @Published private(set) var folders: [FavoriteFolder] = []
    @Published private(set) var openers: [OpenerApp] = []
    @Published private(set) var apps: [AppEntry] = []
    /// 同一份 App 按常用度稳定重排：有输入时拿它排，同分的常用的在前（见 `AppRanking.byPrior`）。换数据时排一次。
    private var appsByPrior: [AppEntry] = []
    /// App 里的具体窗口（微信的小程序、单独弹出的聊天窗口），在「应用」段里和 App 一起排。
    @Published private(set) var windows: [AppWindow] = []
    /// 正在运行的 App（bundle id；没有 bundle id 的记 "path:" + 路径）。行上的「运行中」读它，
    /// 不再每画一行都问一遍系统（按方向键移动时整张表重画，十几个 App 行就是十几次跨进程查询）。
    /// 换数据时算一次，App 启动 / 退出时再算。
    @Published private(set) var runningApps: Set<String> = []
    private var launchObservers: [NSObjectProtocol] = []

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            launchObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunningApps() }
            })
        }
    }

    private func refreshRunningApps() {
        var next = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier {
                next.insert(id)
            } else if let path = AppPaths.installed(app) {
                next.insert("path:" + path)
            }
        }
        if next != runningApps { runningApps = next }
    }

    /// 同 `AppEntry.isRunning` 的口径（有 bundle id 按它，没有按路径），读缓存。
    func isRunning(_ app: AppEntry) -> Bool {
        app.bundleID.map { runningApps.contains($0) } ?? runningApps.contains("path:" + app.path)
    }
    /// ⌘↩ 展开了某一行的「操作」（子状态，Esc 退回原列表）。列表换成对它能做的事，
    /// 输入框用来过滤操作；文件夹的「打开方式」也在这里（原来单独一个子状态）。
    @Published private(set) var actionTarget: SearchRow?
    /// 展开操作前的输入和游标所在行：退回时原样恢复。
    private var savedQuery = ""
    private var savedCursorID: String?
    private var savedCursorIndex = 0

    // MARK: 进程列表（「结束进程…」）

    /// 「结束进程…」展开了进程列表（子状态：Esc / 输入空着按 ⌫ 退回原列表）。它里面还能 ⌘↩ 再进一层操作。
    @Published private(set) var inProcesses = false
    /// Tab 切换：按 CPU 还是按内存排。
    @Published private(set) var processSort: ProcessSort = .cpu
    /// 第一份采样到了没有（没到时列表空着写「正在读取」）。
    @Published private(set) var processesLoaded = false
    /// 已经退出的（还留在原位、标「已退出」，下次重排才拿掉）和正在退出的。
    @Published private(set) var exitedProcesses: Set<String> = []
    @Published private(set) var endingProcesses: Set<String> = []
    /// 按了一次回车、等第二次确认的那一行（结束进程、退出 App 都要按两次）。游标一动就作废。
    @Published private(set) var armedID: String?
    /// 进程列表开 / 关（面板据此开停采样）。
    var onProcessesChange: ((Bool) -> Void)?
    private var processItems: [ProcessItem] = []
    private var processMembers: [String: [ProcessItem]] = [:]
    /// 列表的顺序。**只在改输入、换排序时重排**，之后采样回来只更新数字、新出现的接在末尾、退出的
    /// 留在原位：列表要是每 2 秒按 CPU 重排一次，回车那一瞬间游标底下可能已经换了一个进程。
    private var processOrder: [String] = []
    private var processOrderKey: String?
    /// 每个 id 最后一次见到的样子：退出了还要画它。
    private var processLastSeen: [String: ProcessItem] = [:]
    private var processSavedQuery = ""
    private var processSavedCursorID: String?
    private var processSavedCursorIndex = 0
    /// 重开面板回到进程列表时，第一份采样到了再把游标（和它的操作列表）放回去。
    private var pendingProcessRestore: (cursorID: String?, actions: SubState.Actions?)?

    // MARK: 最近文件（「最近文件…」）

    /// 「最近文件…」展开了文件列表（子状态，同进程列表：Esc / 输入空着按 ⌫ 退回原列表，里面还能 ⌘↩ 一层）。
    @Published private(set) var inRecentFiles = false
    /// 第一份查到了没有（没到写「正在读取」）；第一份就查失败了写「读不到」。
    @Published private(set) var recentFilesLoaded = false
    @Published private(set) var recentFilesFailed = false
    /// 列表开 / 关（面板据此去查 Spotlight；只在进来时查一次，平时不跑）。
    var onRecentFilesChange: ((Bool) -> Void)?
    private var recentFiles: [RecentFile] = []
    private var recentFilesSavedQuery = ""
    private var recentFilesSavedCursorID: String?
    private var recentFilesSavedCursorIndex = 0

    // MARK: 插件列表（股票…）

    /// 进了哪个插件的列表（子状态，同进程列表：Esc / 输入空着按 ⌫ 退回原列表，里面还能 ⌘↩ 一层）。nil = 不在。
    /// 重开面板不回到这一层（`subState` 不记它）：行情这类数据重开时本来就要重新取。
    @Published private(set) var pluginListID: String?
    /// 插件给的行，以及它们对应的输入（打字时上一个输入的回包到了要丢掉）。
    private var pluginRows: [PluginRow] = []
    private var pluginRowsQuery: String?
    /// 第一份到了没有（没到写「正在读取」）；第一份就失败了写「取不到」。
    @Published private(set) var pluginLoaded = false
    @Published private(set) var pluginFailed = false
    private var pluginSavedQuery = ""
    private var pluginSavedCursorID: String?
    private var pluginSavedCursorIndex = 0
    /// 每次进出列表加一：上一轮还在路上的回包丢掉。
    private var pluginGeneration = 0
    private var pluginDebounce: DispatchWorkItem?
    private var pluginTimer: Timer?
    /// 最近一次问插件是什么时候、回没回来：网络慢时定时刷新别越堆越多（上一次 10 秒内还没回来就跳过这一轮）。
    private var pluginRequestStarted: Date?
    /// 最近一次发出去的请求的编号：只有它回来才收转圈（连着打字时，上一个先回来不算）
    private var pluginRequestToken = 0
    /// 输入框右边转圈，只在用户在等的时候转（打字 / 进列表），5 秒一次的定时刷新不转。
    /// - 联网的插件打字搜索：一打字就转，转到最新那次的结果回来（用户 2026-11-06：搜天气没看到转圈 ——
    ///   原来要先等 250ms 合并输入、再等 0.2 秒才转，和风回得快，结果常常在转圈出来之前就到了，中间什么动静都没有）；
    /// - 别的（进列表、清空输入）：0.2 秒还没回来才转，快的时候一闪而过反而像出错。
    @Published private(set) var pluginBusy = false
    private var pluginSpinnerWork: DispatchWorkItem?
    /// 这一轮请求是用户在等的（打字、进列表、加入自选后刷新），不是 5 秒一次的定时刷新
    private var pluginRequestVisible = false

    private func stopPluginSpinner() {
        pluginSpinnerWork?.cancel()
        pluginSpinnerWork = nil
        pluginBusy = false
    }

    /// 请求发出去了：用户在等、转圈还没出来的话，0.2 秒后还没回来就转。
    private func schedulePluginSpinner() {
        guard pluginRequestVisible, !pluginBusy else { return }
        pluginSpinnerWork?.cancel()
        let token = pluginRequestToken
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pluginRequestStarted != nil, self.pluginRequestToken == token else { return }
                self.pluginBusy = true
            }
        }
        pluginSpinnerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
    /// 加入自选之后回到列表：新列表回来时游标落到这一行上（`clearsQuery`）。
    private var pluginPendingCursorID: String?
    /// 插件列表里往下进的层（开发工具箱 → JWT 解码）：空 = 在列表首页。Esc / 空着按 ⌫ 一层层退回
    @Published private(set) var pluginScopes: [PluginScope] = []
    var pluginScope: PluginScope? { pluginScopes.last }

    /// 有新版本的插件（id → 商店里的版本）和正在更新的插件：插件列表底栏左边据此给「更新到 x」（用户 2026-11-24
    /// 要的：进了插件就能看到、就地更新）。由 MRUController 从商店接进来 —— 面板代码不碰 `PluginStore`，官网样例
    /// 程序不编它（同 `suggestions`），样例里这两个一直是空的。
    @Published var pluginUpdates: [String: String] = [:]
    @Published var updatingPlugins: Set<String> = []
    /// 点了「更新到 x」。
    var onPluginUpdate: ((String) -> Void)?
    /// 进了某个插件的列表：借这个时机拉一次商店目录（10 分钟内拉过就不拉），好知道它有没有新版本。
    var onPluginListOpen: ((String) -> Void)?

    /// 在某个二级里（操作列表、进程列表、插件列表）：输入框左边画「‹」，空着按 ⌫ 退回。
    var inSubList: Bool { actionTarget != nil || inProcesses || pluginListID != nil || inRecentFiles }
    /// 输入框右边那个胶囊：在哪一层写哪一层（JWT 解码），首页写插件名
    var pluginListTitle: String? { pluginScope?.title ?? pluginListID.flatMap { plugins.plugin($0)?.title } }

    // MARK: 重开面板回到原来那一层

    /// 关面板时停在主列表之上的哪一层：进程列表、⌘↩ 的操作列表、「打开方式…」的 App 列表，以及那一层
    /// 的输入和选中项。90 秒内重开时原样回去（用户 2026-10-26 要的：之前只记主列表那一层）。
    /// 等确认的那一下（`armedID`）不记：重开后按一下回车就结束进程太危险。
    struct SubState {
        struct Actions {
            let targetID: String
            let query: String
            let cursorID: String?
        }
        struct Processes {
            let query: String
            let sort: ProcessSort
            let cursorID: String?
            /// 关面板那一刻的进程数据：重开时先画它，新采样到了原地更新数字。不留的话重开要等重新采样
            /// （两次读数隔 0.3 秒才算得出 CPU），列表先空着再撑满，闪一下（用户 2026-10-26 看到的）
            let items: [ProcessItem]
            let members: [String: [ProcessItem]]
        }
        struct PluginList {
            let id: String
            let query: String
            let cursorID: String?
            /// 关面板那一刻的行：重开时先画它（不闪一下空的），再按输入重新问插件
            let rows: [PluginRow]
            let rowsQuery: String?
            /// 进到的层（每一层带着它上一层的现场），重开回到同一层、Esc 照样一层层退
            var scopes: [PluginScope] = []
        }
        struct RecentFiles {
            let query: String
            let cursorID: String?
            /// 关面板那一刻的列表：重开时先画它，重新查回来原地换
            let files: [RecentFile]
        }
        var processes: Processes?
        var pluginList: PluginList?
        var recentFiles: RecentFiles?
        var actions: Actions?
        var openWith: (selection: FileSelection, openers: [OpenerApp], query: String, cursorID: String?)?
    }

    var subState: SubState? {
        var state = SubState()
        if inProcesses {
            state.processes = SubState.Processes(query: actionTarget != nil ? savedQuery : query, sort: processSort,
                                                 cursorID: actionTarget != nil ? savedCursorID : selectedRow?.id,
                                                 items: processesLoaded ? processItems : [],
                                                 members: processesLoaded ? processMembers : [:])
        }
        if let id = pluginListID {
            state.pluginList = SubState.PluginList(id: id, query: actionTarget != nil ? savedQuery : query,
                                                   cursorID: actionTarget != nil ? savedCursorID : selectedRow?.id,
                                                   rows: pluginRows, rowsQuery: pluginRowsQuery, scopes: pluginScopes)
        }
        if inRecentFiles {
            state.recentFiles = SubState.RecentFiles(query: actionTarget != nil ? savedQuery : query,
                                                     cursorID: actionTarget != nil ? savedCursorID : selectedRow?.id,
                                                     files: recentFilesLoaded ? recentFiles : [])
        }
        if let target = actionTarget {
            if case .selection(let selection) = target {
                state.openWith = (selection, selectionOpeners, query, selectedRow?.id)
            } else {
                state.actions = SubState.Actions(targetID: target.id, query: query, cursorID: selectedRow?.id)
            }
        }
        return state.processes == nil && state.pluginList == nil && state.recentFiles == nil
            && state.actions == nil && state.openWith == nil ? nil : state
    }

    /// 主列表已经按上次的输入和游标恢复好了，再一层层进去。对象不在了（标签关了、进程退了）就停在上一层。
    func restore(_ state: SubState) {
        // 最近文件下面还能再有一层（⌘↩ 的操作、某个文件的「打开方式…」）：先回到文件列表，再往下
        if let files = state.recentFiles {
            showRecentFiles(cached: files.files.isEmpty ? nil : files.files)
            setQueryQuietly(files.query)
            refilter(keepCursorOn: files.cursorID)
        }
        if let openWith = state.openWith {
            showOpenWith(openWith.selection, openers: openWith.openers)
            restoreLayerInput(openWith.query, cursorID: openWith.cursorID)
        } else if let processes = state.processes {
            showProcesses()
            processSort = processes.sort
            if processes.items.isEmpty {
                // 关的时候还没读到：等第一份采样到了再放游标
                restoreLayerInput(processes.query, cursorID: nil)
                pendingProcessRestore = (processes.cursorID, state.actions)
            } else {
                // 先画关面板时那份（不闪），重新采样回来走原地更新（`setProcesses`）
                processItems = processes.items
                processMembers = processes.members
                processesLoaded = true
                setQueryQuietly(processes.query)
                refilter(keepCursorOn: processes.cursorID)
                if let actions = state.actions { reopenActions(actions) }
            }
        } else if let list = state.pluginList {
            showPluginList(list.id, restoring: list)
            if let actions = state.actions { reopenActions(actions) }
        } else if let actions = state.actions {
            if pathTask != nil, !rows.contains(where: { $0.id == actions.targetID }) {
                pathIntent = .restore(actions)
            } else {
                reopenActions(actions)
            }
        }
    }

    private func reopenActions(_ actions: SubState.Actions) {
        guard let index = rows.firstIndex(where: { $0.id == actions.targetID }) else { return }
        setCursor(index, source: .keyboard)
        guard showActions() else { return }
        restoreLayerInput(actions.query, cursorID: actions.cursorID)
    }

    private func restoreLayerInput(_ text: String, cursorID: String?) {
        if !text.isEmpty { query = text }
        if let cursorID, let index = rows.firstIndex(where: { $0.id == cursorID }) {
            setCursor(index, source: .keyboard)
        }
    }
    /// 程序自己改输入（进出操作列表）：不重算、不去问历史，调用方自己 refilter。
    private var settingQueryQuietly = false
    /// 「全部」模式没输入时列什么（设置项，⌘E 和跨浏览器面板各一项，打开时传进来）。
    var allEmptyContent: EmptyContent = .tabs
    /// 「最近使用」的行，已按最近用过排好（MRUController 合的表，见 `RecentMix`）。
    private var recent: [SearchRow] = []
    /// 「最近使用」每一行离开它的时间（行 id → 毫秒）：行尾「x 前」写的是离开多久了。
    private(set) var recentLeftAt: [String: Double] = [:]
    /// 列表此刻就是「最近使用」那张混排表（上面可能还有一段「推荐」，行的画法和它一样）。
    var showingRecent: Bool { layout.contains { $0.kind == .recent } }
    /// 第 index 行所在的段（没分段的表是 nil）。
    func sectionKind(at index: Int) -> SearchSectionKind? {
        guard mode == .all, actionTarget == nil else { return nil }
        var start = 0
        for spec in layout {
            if index < start + spec.count { return spec.kind }
            start += spec.count
        }
        return nil
    }
    /// 混排的段（最近使用、推荐、最佳匹配）：分组头说不出这一行是什么，行的副标题开头写分类名
    ///（「最近关闭 · github.com」），别的段由分组头说（用户 2026-11-23 定的统一写法）。
    func inMixedSection(_ index: Int) -> Bool {
        switch sectionKind(at: index) {
        case .recent, .suggested, .top: return true
        default: return false
        }
    }
    /// 打开面板、改完输入后游标默认落在哪一行。一般是第 0 行；首页上面有「推荐」时落在「最近使用」
    /// 第一行 —— 回车照旧回到上一个（用户 2026-09-29 定的规矩），按 ↑ 才进推荐。
    private var defaultCursor = 0
    /// 「全部」模式下列表由哪几段拼成（按顺序），`sections` 据此切段。其他模式为空。
    private struct SectionSpec {
        let kind: SearchSectionKind
        let count: Int
        var hidden = 0
        var moreUnknown = false
    }
    private var layout: [SectionSpec] = []
    /// 站内搜索模板（设置里维护），Tab 操作列表里「搜索」后面的那几条。
    var siteSearches: [SiteSearch] = []
    /// 「搜索」那一行会发给哪个浏览器（bundle id），行首画它的图标。
    @Published var searchBrowser: String?
    /// 浏览器历史：按输入实时问扩展，回来的是**针对某个查询**的结果，
    /// 和当前输入不一致就不画（用户已经接着敲了）。
    private var history: [HistoryInfo] = []
    private var historyQuery = ""
    /// 输入变了（去掉首尾空白后）。MRUController 靠它去问扩展要历史。
    var onQueryChange: ((String) -> Void)?
    @Published var query = "" {
        didSet {
            guard oldValue != query, !settingQueryQuietly else { return }
            armedID = nil
            if !inSubList { lookupPath() }
            refilter(keepCursorOn: nil)
            // 插件列表里的输入交给插件去搜（不去问历史记录）
            if pluginListID != nil, actionTarget == nil {
                requestPluginRows(immediately: query.trimmingCharacters(in: .whitespaces).isEmpty)
                return
            }
            // 操作列表、进程列表、最近文件里的输入只是在过滤它们，不去问历史记录
            guard actionTarget == nil, !inProcesses, pluginListID == nil, !inRecentFiles else { return }
            onQueryChange?(query.trimmingCharacters(in: .whitespaces))
        }
    }
    /// Tab 循环的模式顺序（设置里可调），以及当前模式。
    @Published var modes: [SearchMode] = SearchMode.allCases
    @Published private(set) var mode: SearchMode = .all
    /// 模式变了（历史记录模式要去问扩展要最近的）。
    var onModeChange: ((SearchMode) -> Void)?
    @Published private(set) var rows: [SearchRow] = [] {
        // 行数 / 分组头变了面板要改高度。放 didSet 而不是订阅 $rows：@Published 在
        // willSet 发出，那时窗口先缩、内容后换，肉眼就是闪一下；didSet 里值已落定，
        // 同步改窗口尺寸时 SwiftUI 会在同一次布局里换上新内容。
        didSet {
            rowsAreAllTabs = !rows.isEmpty && rows.allSatisfy { if case .tab = $0 { return true } else { return false } }
            let height = contentHeight
            if height != lastContentHeight {
                lastContentHeight = height
                onContentHeightChange?(height)
            }
            reloadIcons()
        }
    }
    @Published private(set) var cursor = 0
    /// favicon，按 favIconUrl 索引（活标签和已关闭共用一份）。
    @Published var icons: [String: IconInfo] = [:]
    /// ⌘ 正被按着：行尾显示 ⌘1–⌘9 的角标。
    @Published var commandHeld = false
    /// ⌥ 正被按着：App 行副标题末尾显示版本号。
    @Published var optionHeld = false
    /// 跨浏览器且不止一条连接（多个浏览器，或同一个浏览器多个 Profile）：要标 Profile 名认归属。
    @Published var showBrowserBadges = false
    /// 归属标记只有一条规则（用户 2026-09-27：图标、名字时有时无看不懂）：浏览器图标
    /// 只在真有多个浏览器时画，回答「在哪个浏览器」；Profile 名只在同一个浏览器开了多个
    /// Profile 时写，回答「在哪个 Profile」。每种行（标签、最近关闭、书签、历史）都一样。
    /// 浏览器图标是行首图标右下角的角标（2026-10-20 从行尾挪过去，行尾留给时间）；
    /// 标签和 App 混排的表里只有一个浏览器也画（见 `drawsBrowserBadges`）。
    var showBrowserIcons = false
    /// 网页类的行画不画浏览器角标。只有一个浏览器时，标签和 App 混排的两张表也画，一眼分出哪行是网页
    ///（Teams 网页和 Teams App 的图标一个样）：「最近使用」（2026-10-20）、「全部」有输入时（2026-10-23）。
    /// 「全部」看有没有输入、不看有没有 App 命中，否则角标随输入时有时无。
    var drawsBrowserBadges: Bool {
        showBrowserIcons || showingRecent
            || (mode == .all && !query.trimmingCharacters(in: .whitespaces).isEmpty)
    }
    /// 打开面板时的前台 App：窗口命令（居中、左半屏……）动的是它的焦点窗口。前台是 TabFlick 自己时 nil。
    var windowTarget: WindowTarget?
    /// 插件（计算器、窗口命令、结束进程、App 命令…）。MRUController 接 `PluginRegistry.shared`；
    /// 默认这一份不存盘、全开着（官网样例程序用，别读写本机真实的设置）。
    var plugins = PluginRegistry(defaults: nil)
    /// 命令的自定义关键词（命令 id → 关键词）。MRUController 接 `CommandKeywordStore.shared`；样例程序没有。
    var commandKeywords: (String) -> [String] = { _ in [] }
    private var pluginContext: PluginContext { PluginContext(windowTarget: windowTarget) }
    /// 打开面板那一刻前台是访达：「打开方式…」命令只在这时列（Raycast 也要求访达在前台）。
    var finderFront = false
    /// 打开面板时预读到的访达选中项（「打开方式…」的副标题写它的名字）。
    var finderSelection: FileSelection?
    /// 「打开方式…」展开后列的 App（`showOpenWith` 时传进来）。
    private var selectionOpeners: [OpenerApp] = []
    /// 要用到的扩展该更新了（MRUController 打开面板时算好）：底栏左边给一个提示胶囊。
    @Published var extensionOutdated = false
    /// 点了那个提示胶囊。
    var onExtensionUpdateTap: (() -> Void)?
    /// 某一行属于哪个浏览器、哪个 Profile（Profile 名只在需要区分时有值），MRUController 提供。
    var badgeProvider: ((SearchRow) -> (browser: String?, profile: String?))?
    /// 这个标签是置顶标签且漂离了原始地址时，给出那个地址（MRUController 提供）；否则 nil。
    var pinnedHomeProvider: ((SwitcherItem) -> String?)?
    /// 网页类的行 ⌘↩ 里「用 X 打开」的候选浏览器（MRUController 接 `WebOpeners.current`）。
    var webOpenerProvider: (() -> [WebOpener])?

    private var lastContentHeight: CGFloat = -1
    var onContentHeightChange: ((CGFloat) -> Void)?

    /// 按行的图标键取已缓存的图标（MRUController 提供）。
    var iconProvider: (([String]) -> [String: IconInfo])?
    /// 这些行还没有图标，去要（参数 key + 页面地址）。
    var onMissingIcons: (([(key: String, url: String)]) -> Void)?

    /// 行变了 / 图标到了：按当前行重新拿一遍图标，缺的报上去。
    func reloadIcons() {
        var keys = rows.map(\.favIconUrl)
        if let opener = openers.first { keys.append("file:" + opener.path) }
        // 底栏左边画二级的对象：「打开方式…」的对象（访达选中项）不在任何一行里，单独要
        if let target = actionTarget { keys.append(target.favIconUrl) }
        if let provider = iconProvider { icons = provider(keys) }
        let missing = rows.compactMap { row -> (key: String, url: String)? in
            guard let url = row.faviconPageURL, !row.favIconUrl.isEmpty,
                  icons[row.favIconUrl] == nil else { return nil }
            return (row.favIconUrl, url)
        }
        if !missing.isEmpty { onMissingIcons?(missing) }
    }

    /// 游标这次是被谁移动的。只有键盘移动才自动滚动 —— 理由同 SwitcherModel：
    /// hover 改游标 → 滚动 → 鼠标下换了一行 → 又 hover，游标会一路飞到底。
    private(set) var cursorSource: CursorSource = .keyboard
    /// 这次输入之后用户自己选过没有（方向键、鼠标悬停、回到上次选的那一行）。没选过时游标
    /// 只是停在默认位置，数据晚到重排（历史回包、MRU 推送）要跟着默认位置走：跟着原来那一项
    /// 的话，晚到的历史被提成「最佳匹配」排到最前，高亮却在第二行，回车打开的不是屏上说的
    /// 那条（用户 2026-09-29 截图报的）。
    private var cursorTouched = false
    /// 用户自己改了输入（打字、删字、Esc 清空）就加一：列表回到顶靠它（见 `list` 里的说明）。
    /// 进出操作列表、重开面板恢复现场这些程序改的输入不算。
    @Published private(set) var userEdits = 0
    func noteUserEdit() { userEdits &+= 1 }

    /// 跨浏览器面板（⌥Space 那个键，打开时定死）。
    var isGlobal = false
    /// 跨浏览器面板是在浏览器前台打开的：那个浏览器（多 Profile 时是前台那个）正显示的标签。
    /// 别的 App 前台时 nil。MRUController 打开时算好。
    var globalCurrentID: String?

    /// 当前标签。行尾用「当前」代替时间；没输入时放在第二行（见 `modeRows` 的 `.tabs`）。
    /// 浏览器内是 `all` 的首项；跨浏览器时只有浏览器在前台才有 —— 别的 App 前台时首项是
    /// 最后在看的那个网页，正是最可能要回去的，照常排第一。
    var currentID: String? { isGlobal ? globalCurrentID : all.first?.id }


    /// 列表按段切开。「全部」里每种内容一段、带头：分组头的有无**不能**看「前面有没有别的段」——
    /// 2026-09-27 用户截图：活标签排在最前时没有头，下面的「历史记录」有，读起来标签是无名的一段。
    /// 段序和 `allRows` 拼行的顺序一致：（操作）→ 应用 → 文件夹 → 活标签 → 已关闭 → 书签 → 历史 →（操作）。
    /// 操作段在前还是垫底见 `allRows` 末尾。操作子状态下整张表一段、不带头。视图按它画 Section，版面（`layoutWalk`）按它排。
    var sections: [SearchSection] {
        guard !rows.isEmpty else { return [] }
        guard mode == .all, actionTarget == nil, !layout.isEmpty else {
            return [SearchSection(id: "rows", title: nil, range: rows.indices)]
        }
        var out: [SearchSection] = []
        var start = 0
        for spec in layout {
            let end = min(start + spec.count, rows.count)
            guard end > start else { continue }
            let truncated = spec.hidden > 0 || spec.moreUnknown
            let jump = truncated ? spec.kind.mode.flatMap { modes.contains($0) ? $0 : nil } : nil
            out.append(SearchSection(id: spec.kind.rawValue, title: spec.kind.title, range: start..<end,
                                     hidden: spec.hidden, moreUnknown: spec.moreUnknown, jump: jump))
            start = end
        }
        if start < rows.count { out.append(SearchSection(id: "rest", title: nil, range: start..<rows.count)) }
        return out
    }

    /// 重复标签：同一条连接（浏览器 / Profile）里网址**完全相同**的有几个。数据换了算一次，
    /// 画行时只查表。不去掉 # 再比：Gmail、单页应用靠 # 区分页面（`#inbox` 和
    /// `#inbox/某封邮件`），去掉就会把两封不同的邮件当成重复、一键关掉 —— 关标签是破坏性
    /// 动作，宁可少认几个也不能误关。
    private var duplicateCounts: [String: Int] = [:]

    nonisolated static func duplicateKey(_ item: SwitcherItem) -> String {
        item.clientID.uuidString + "|" + item.tab.url
    }

    func duplicateCount(of item: SwitcherItem) -> Int { duplicateCounts[Self.duplicateKey(item)] ?? 1 }

    /// 能不能在面板里关标签：只剩一个标签时不关 —— 关掉浏览器窗口就跟着没了。
    var canCloseTabs: Bool { all.count > 1 }
    /// 鼠标此刻停在哪一行（行的悬停回调维护）。不发布：只给面板的右键拦截用，不驱动界面。
    var pointerIndex: Int?
    /// 列表里全是浏览器标签（「浏览器标签」模式、⌘E 没输入时）。
    private var rowsAreAllTabs = false
    /// 悬停出关标签的 ✕：只在全是标签的列表里给（用户 2026-09-29 定的）。「全部」有输入、「最近使用」
    /// 这些混排的列表里，有的行有 ✕、有的没有，看着乱；那里关标签走 ⌘↩ 的「关闭」。
    var showsCloseButtons: Bool { canCloseTabs && rowsAreAllTabs }

    var onPick: ((SearchRow) -> Void)?
    /// 要求关掉某个活标签（参数 item.id）。
    var onCloseTab: ((String) -> Void)?

    /// 标题 → 拼音索引的缓存。逐字转拼音不算便宜，标题在两次刷新之间基本不变。
    private var pinyinCache: [String: (full: String, initials: String)] = [:]
    /// 「标题 + 网址」→ 候选项。候选项建的时候就把匹配用的小写字节算好（见 SearchCandidate），
    /// 每次按键只查字典、不再重算。标题会变（标签加载中），攒太多就整个清掉重来。
    private var candidateCache: [String: SearchCandidate] = [:]

    /// `touched: false` 只给默认落位用，其余一律算用户选的（见 `cursorTouched`）。
    func setCursor(_ index: Int, source: CursorSource, touched: Bool = true) {
        if index != cursor, armedID != nil { armedID = nil }
        cursorSource = source
        cursorTouched = touched
        cursor = index
    }

    /// Tab / ⇧Tab：按设置里的顺序循环模式。
    func cycleMode(_ delta: Int) {
        // 操作列表里 Tab 不切模式（先 Esc 退回去）；进程列表里点模式标签是换排序
        if inProcesses, actionTarget == nil { toggleProcessSort(); return }
        guard pluginListID == nil, !inRecentFiles else { return }
        guard actionTarget == nil, let index = modes.firstIndex(of: mode), modes.count > 1 else { return }
        select(modes[(index + delta + modes.count) % modes.count])
    }

    func select(_ next: SearchMode, keepCursorOn keep: String? = nil) {
        guard next != mode else { return }
        mode = next
        lookupPath()
        refilter(keepCursorOn: keep)
        onModeChange?(next)
    }

    /// 输入框里按了 Tab / ⇧Tab。「全部」里游标所在那段被截断了（分组头写着「还有 N 条 ⇥」）
    /// 时 Tab 直接进那一类看全部，游标留在同一条上；其余照常按顺序切模式。
    /// 点模式标签不走这里（那是明确的「切下一个」）。
    func tabPressed(_ delta: Int) {
        if inProcesses, actionTarget == nil {
            toggleProcessSort()
            return
        }
        guard pluginListID == nil, !inRecentFiles else { return }
        if delta > 0, actionTarget == nil, mode == .all,
           let jump = sections.first(where: { $0.range.contains(cursor) })?.jump {
            select(jump, keepCursorOn: selectedRow?.id)
            return
        }
        cycleMode(delta)
    }

    /// 回到顺序里的第一个模式（打开面板时、Esc 时）。返回 true 表示确实切回去了。
    @discardableResult
    func resetMode() -> Bool {
        guard let first = modes.first, first != mode else { return false }
        select(first)
        return true
    }

    /// Esc 一层层往回退（照 Raycast；用户 2026-09-27：带着输入按 Esc 整个面板没了太突然）：
    /// 操作列表展开着就先退回 → 有输入就清空、回到这个模式的首页 → 不在第一个模式就回去 →
    /// 都不是才关面板（返回 false）。组字中的 Esc 归输入法，走不到这里。
    func escape() -> Bool {
        if actionTarget != nil {
            leaveActions()
            return true
        }
        if inProcesses {
            if !query.isEmpty {
                query = ""
                noteUserEdit()
            } else {
                leaveProcesses()
            }
            return true
        }
        if inRecentFiles {
            if !query.isEmpty {
                query = ""
                noteUserEdit()
            } else {
                leaveRecentFiles()
            }
            return true
        }
        if pluginListID != nil {
            if !query.isEmpty {
                query = ""
                noteUserEdit()
            } else if !pluginScopes.isEmpty {
                leavePluginScope()
            } else {
                leavePluginList()
            }
            return true
        }
        if !query.isEmpty {
            query = ""
            noteUserEdit()
            return true
        }
        return resetMode()
    }

    /// 换一份数据。面板开着时 MRU 推送也会走这里，游标尽量留在原来那一项上；
    /// 每次打开（`keepCursor: false`）则从头算 —— 面板常驻，上一轮的游标还留在
    /// 模型里，继承它会落到刚切过去的那个标签，也就是现在的「当前」，毫无意义。
    func setItems(_ items: [SwitcherItem], closed: [ClosedTab], bookmarks: [BookmarkInfo],
                  folders: [FavoriteFolder] = [], apps: [AppEntry] = [], openers: [OpenerApp] = [],
                  windows: [AppWindow] = [], recent: [SearchRow] = [], recentLeftAt: [String: Double] = [:],
                  keepCursor: Bool = true) {
        let keep = keepCursor && rows.indices.contains(cursor) ? rows[cursor].id : nil
        let previousIndex = cursor
        all = items
        self.recent = recent
        self.recentLeftAt = recentLeftAt
        refreshRunningApps()
        var counts: [String: Int] = [:]
        for item in items where item.tab.url.hasPrefix("http") { counts[Self.duplicateKey(item), default: 0] += 1 }
        duplicateCounts = counts
        self.closed = closed
        self.bookmarks = bookmarks
        self.folders = folders
        self.apps = apps
        appsByPrior = AppRanking.byPrior(apps, prior: \.prior)
        self.windows = windows
        self.openers = openers
        if keepCursor {
            refreshInPlace(keep: keep, previousIndex: previousIndex)
        } else {
            refilter(keepCursorOn: nil)
        }
    }

    /// 数据刷新（MRU 推送、面板里关了标签、历史回包）而查询没变：**不滚动**。
    /// 用户选过某一行，游标就留在那一行；那一行没了（刚被关掉的就是游标所在那行——悬停时
    /// 游标跟着鼠标）就落到同一位置的下一行。之前退回第 1 行并按键盘移动处理，列表跳回顶部
    /// （用户 2026-09-26 反馈：标签多时关一个就回到顶上）。没选过就留在新排序的默认位置。
    private func refreshInPlace(keep: String?, previousIndex: Int) {
        // 进程列表（连同它里面的操作列表）不靠这些数据：别跟着重算，重算会挪游标、把等确认的那一下作废
        guard !inProcesses, pluginListID == nil, !inRecentFiles else { return }
        let touched = cursorTouched
        refilter(keepCursorOn: nil)
        guard !rows.isEmpty else { return }
        guard touched else {
            setCursor(cursor, source: .mouse, touched: false)   // 换成 .mouse 只为不滚动
            return
        }
        if let keep, let index = rows.firstIndex(where: { $0.id == keep }) {
            setCursor(index, source: .mouse)
        } else {
            setCursor(min(previousIndex, rows.count - 1), source: .mouse)
        }
    }

    private var pathHit: SearchPath?
    private(set) var pathTask: Task<Void, Never>?
    private enum PathIntent { case open, actions, restore(SubState.Actions) }
    private var pathIntent: PathIntent?

    func cancelPathLookup() {
        pathTask?.cancel()
        pathTask = nil
        pathIntent = nil
        pathHit = nil
    }

    /// 目录可能在外接盘上。只在主列表输入变化时查一次，MRU 和历史回包沿用结果。
    private func lookupPath() {
        cancelPathLookup()
        guard mode == .all, let candidate = SearchPath.candidate(query) else { return }
        pathTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let hit = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: SearchPath.resolve(candidate))
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.pathTask = nil
            let intent = self.pathIntent
            self.pathIntent = nil
            self.pathHit = hit
            guard !self.inSubList, hit != nil else { return }
            self.refreshInPlace(keep: self.selectedRow?.id, previousIndex: self.cursor)
            guard !self.cursorTouched else { return }
            switch intent {
            case .open: self.submit()
            case .actions: self.showActions()
            case .restore(let actions): self.reopenActions(actions)
            case nil: break
            }
        }
    }

    /// 粘贴后立即回车时等本次检查完成，避免把本地路径发给搜索引擎。
    func submit() {
        if pathTask != nil, !cursorTouched, !inSubList {
            pathIntent = .open
        } else if let row = selectedRow {
            onPick?(row)
        }
    }

    func quickPick(_ index: Int) {
        if index == 0, pathTask != nil, !inSubList {
            // ⌘1 明确选第一行，覆盖此前的悬停或方向键选择。
            setCursor(0, source: .keyboard, touched: false)
            pathIntent = .open
        } else if rows.indices.contains(index) {
            onPick?(rows[index])
        }
    }

    /// 游标所在的那一行（没有行时 nil）。
    var selectedRow: SearchRow? { rows.indices.contains(cursor) ? rows[cursor] : nil }

    /// 主列表层面的输入和选中项：在操作列表 / 进程列表里就取展开前的那份（恢复现场用）。
    var baseQuery: String {
        pluginListID != nil ? pluginSavedQuery : inProcesses ? processSavedQuery
            : inRecentFiles ? recentFilesSavedQuery : actionTarget != nil ? savedQuery : query
    }
    var baseCursorID: String? {
        pluginListID != nil ? pluginSavedCursorID
            : inProcesses ? processSavedCursorID : inRecentFiles ? recentFilesSavedCursorID
            : actionTarget != nil ? savedCursorID : selectedRow?.id
    }

    /// ⌘↩：展开游标那一行的操作。这一行没有二级（搜索、网址直达、操作本身）就什么都不做。
    @discardableResult
    func showActions() -> Bool {
        if pathTask != nil, !cursorTouched, !inSubList {
            pathIntent = .actions
            return false
        }
        guard actionTarget == nil, let target = selectedRow, hasActions(target) else { return false }
        armedID = nil
        savedQuery = query
        savedCursorID = target.id
        savedCursorIndex = cursor
        actionTarget = target
        setQueryQuietly("")
        refilter(keepCursorOn: nil)
        return true
    }

    /// 「打开方式…」命令：列表换成能打开访达选中项目的 App。和 ⌘↩ 同一个子状态：打字过滤、
    /// Esc / ⌫ 退回原列表并恢复输入。读选中项是异步的，回来时用户已经进了别的二级就不管了。
    func showOpenWith(_ selection: FileSelection, openers: [OpenerApp]) {
        guard actionTarget == nil else { return }
        selectionOpeners = openers
        savedQuery = query
        savedCursorID = selectedRow?.id
        savedCursorIndex = cursor
        actionTarget = .selection(selection)
        setQueryQuietly("")
        refilter(keepCursorOn: nil)
    }

    /// 退回原列表：输入和游标都恢复。执行完「关闭 / 移除」这类操作也走这里 ——
    /// 先退回（游标回到那一行），数据随后刷新时那一行没了，游标落在同一位置的下一行。
    func leaveActions() {
        guard actionTarget != nil else { return }
        actionTarget = nil
        armedID = nil
        setQueryQuietly(savedQuery)
        refilter(keepCursorOn: savedCursorID)
        if let savedCursorID, rows.firstIndex(where: { $0.id == savedCursorID }) == nil, !rows.isEmpty {
            setCursor(min(savedCursorIndex, rows.count - 1), source: .keyboard)
        }
    }

    /// 面板收起 / 重新打开：丢掉操作子状态，不恢复什么。
    func clearActions() {
        actionTarget = nil
        closeProcesses()
        closePluginList()
        closeRecentFiles()
    }

    /// 「结束进程…」：列表换成进程。和 ⌘↩ 的二级一个用法：打字过滤、Esc / ⌫ 退回原列表并恢复输入。
    func showProcesses() {
        guard actionTarget == nil, !inProcesses, pluginListID == nil, !inRecentFiles else { return }
        processSavedQuery = query
        processSavedCursorID = selectedRow?.id
        processSavedCursorIndex = cursor
        inProcesses = true
        processesLoaded = false
        processItems = []
        processMembers = [:]
        processOrder = []
        processOrderKey = nil
        processLastSeen = [:]
        exitedProcesses = []
        endingProcesses = []
        pendingProcessRestore = nil
        setQueryQuietly("")
        refilter(keepCursorOn: nil)
        onProcessesChange?(true)
    }

    /// 退回原列表：输入和游标都恢复。
    func leaveProcesses() {
        guard inProcesses else { return }
        closeProcesses()
        setQueryQuietly(processSavedQuery)
        refilter(keepCursorOn: processSavedCursorID)
        if let processSavedCursorID, rows.firstIndex(where: { $0.id == processSavedCursorID }) == nil, !rows.isEmpty {
            setCursor(min(processSavedCursorIndex, rows.count - 1), source: .keyboard)
        }
    }

    /// 停掉进程列表（面板关了也走这里：不在看就别再采样）。
    func closeProcesses() {
        guard inProcesses else { return }
        inProcesses = false
        armedID = nil
        pendingProcessRestore = nil
        onProcessesChange?(false)
    }

    /// 「最近文件…」：列表换成 30 天内打开过的文件。和进程列表一个用法：打字过滤、Esc / ⌫ 退回原列表并恢复输入。
    /// `cached` = 上一次查到的（重进列表、重开面板）：先画它不闪一下空的，重新查回来原地换。
    func showRecentFiles(cached: [RecentFile]? = nil) {
        guard actionTarget == nil, !inProcesses, pluginListID == nil, !inRecentFiles else { return }
        recentFilesSavedQuery = query
        recentFilesSavedCursorID = selectedRow?.id
        recentFilesSavedCursorIndex = cursor
        inRecentFiles = true
        recentFiles = cached ?? []
        recentFilesLoaded = cached != nil
        recentFilesFailed = false
        setQueryQuietly("")
        refilter(keepCursorOn: nil)
        onRecentFilesChange?(true)
    }

    /// 退回原列表：输入和游标都恢复。
    func leaveRecentFiles() {
        guard inRecentFiles else { return }
        closeRecentFiles()
        setQueryQuietly(recentFilesSavedQuery)
        refilter(keepCursorOn: recentFilesSavedCursorID)
        if let id = recentFilesSavedCursorID, rows.firstIndex(where: { $0.id == id }) == nil, !rows.isEmpty {
            setCursor(min(recentFilesSavedCursorIndex, rows.count - 1), source: .keyboard)
        }
    }

    /// 不在看了（退回、面板关了）：还在查的那次不要了。
    func closeRecentFiles() {
        guard inRecentFiles else { return }
        inRecentFiles = false
        onRecentFilesChange?(false)
    }

    /// 查回来了（nil = 查询失败）。第一份按当前输入排；先画过缓存的，就只换内容、游标留在原来那一项（同插件列表）。
    func setRecentFiles(_ files: [RecentFile]?) {
        guard inRecentFiles else { return }
        guard let files else {
            if !recentFilesLoaded {
                recentFilesLoaded = true
                recentFilesFailed = true
                if actionTarget == nil { refilter(keepCursorOn: nil) }
            }
            return
        }
        let first = !recentFilesLoaded
        recentFiles = files
        recentFilesLoaded = true
        recentFilesFailed = false
        guard actionTarget == nil else { return }   // 在某个文件的操作里：退回来时再按新的排
        if first {
            refilter(keepCursorOn: nil)
            return
        }
        let keep = selectedRow?.id
        let touched = cursorTouched
        let previous = cursor
        rows = recentFileRows(query.trimmingCharacters(in: .whitespaces))
        if touched, let keep, let index = rows.firstIndex(where: { $0.id == keep }) {
            setCursor(index, source: .mouse)
        } else if !rows.isEmpty {
            setCursor(min(previous, rows.count - 1), source: .mouse, touched: touched)
        }
    }

    /// 最近文件的行：没输入按打开时间从新到旧；有输入按文件名（认拼音）筛，所在位置也算
    ///（打「Downloads」「iCloud」筛出那里的），名字命中的排前，一样的保持时间顺序。
    private func recentFileRows(_ trimmed: String) -> [SearchRow] {
        guard !trimmed.isEmpty else { return recentFiles.map(SearchRow.file) }
        let candidates = recentFiles.map { candidate(title: $0.name, url: $0.folder, identity: $0.path) }
        return TabSearch.rank(candidates, query: trimmed).map { .file(recentFiles[$0]) }
    }

    /// 插件的列表（股票…）：列表换成插件给的行。和进程列表一个用法：打字交给插件去搜、Esc / ⌫ 退回原列表。
    /// 没输入时（股票的自选）面板开着每 5 秒刷新一次，面板关了、退出列表就停（没在看就不取）。
    func showPluginList(_ id: String, restoring saved: SubState.PluginList? = nil) {
        guard actionTarget == nil, !inProcesses, pluginListID == nil, !inRecentFiles, plugins.plugin(id) != nil else { return }
        pluginSavedQuery = query
        pluginSavedCursorID = selectedRow?.id
        pluginSavedCursorIndex = cursor
        pluginListID = id
        pluginScopes = saved?.scopes ?? []
        pluginRows = saved?.rows ?? []
        pluginRowsQuery = saved?.rowsQuery
        pluginLoaded = !(saved?.rows.isEmpty ?? true)
        updatePluginClock()
        pluginFailed = false
        pluginGeneration += 1
        // 重开回来：先画关面板时那份、游标放回原来那一行，再按输入重新问（同一个输入只换数字，游标不动）
        setQueryQuietly(saved?.query ?? "")
        refilter(keepCursorOn: saved?.cursorID)
        if let id = saved?.cursorID, let index = rows.firstIndex(where: { $0.id == id }) {
            setCursor(index, source: .keyboard)
        }
        requestPluginRows(immediately: true)
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pluginListID != nil, self.actionTarget == nil,
                      self.query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                if let started = self.pluginRequestStarted, Date().timeIntervalSince(started) < 10 { return }
                self.requestPluginRows(immediately: true, background: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pluginTimer = timer
        onPluginListOpen?(id)
    }

    /// 插件更新装好了（注册表里已经是新版本的实例）：正开着它的列表就按当前这一层、当前输入重新问一次。
    /// 留着现在的行，新的回来了原地换（同一个输入只换内容，游标不动），不先清空闪一下。
    /// 旧版本还在路上的回包作废：晚到的话会把新版本的行盖回去，要等下一次 5 秒刷新才换回来。
    func pluginDidUpdate(_ id: String) {
        guard pluginListID == id else { return }
        pluginGeneration += 1
        requestPluginRows(immediately: true)
    }

    /// 退回原列表：输入和游标都恢复。
    func leavePluginList() {
        guard pluginListID != nil else { return }
        closePluginList()
        setQueryQuietly(pluginSavedQuery)
        refilter(keepCursorOn: pluginSavedCursorID)
        if let id = pluginSavedCursorID, rows.firstIndex(where: { $0.id == id }) == nil, !rows.isEmpty {
            setCursor(min(pluginSavedCursorIndex, rows.count - 1), source: .keyboard)
        }
    }

    /// 进这一行的下一层（动作带 `enter`）：记下这一层的现场，输入清空，列表换成插件给这一层的行。
    func enterPluginScope(_ action: PluginRowAction, on row: PluginRow) {
        guard pluginListID == row.pluginID, actionTarget == nil else { return }
        pluginScopes.append(PluginScope(
            id: row.id, title: row.title, placeholder: action.enterPlaceholder, empty: action.enterEmpty,
            savedQuery: query, savedCursorID: selectedRow?.id, savedCursorIndex: cursor,
            savedRows: pluginRows, savedRowsQuery: pluginRowsQuery))
        switchPluginLevel(rows: [], rowsQuery: nil, query: "", cursorID: nil, cursorIndex: 0)
    }

    /// 退回上一层：输入、行、游标都是进去之前那样，再按原来的输入重新问一次（同一个输入只换数字，游标不动）。
    private func leavePluginScope() {
        guard let scope = pluginScopes.popLast() else { return }
        switchPluginLevel(rows: scope.savedRows, rowsQuery: scope.savedRowsQuery, query: scope.savedQuery,
                          cursorID: scope.savedCursorID, cursorIndex: scope.savedCursorIndex)
    }

    private func switchPluginLevel(rows saved: [PluginRow], rowsQuery: String?, query text: String,
                                   cursorID: String?, cursorIndex: Int) {
        pluginGeneration += 1
        pluginDebounce?.cancel()
        pluginRequestStarted = nil
        pluginRequestToken += 1
        pluginPendingCursorID = nil
        stopPluginSpinner()
        pluginRows = saved
        pluginRowsQuery = rowsQuery
        pluginLoaded = !saved.isEmpty
        pluginFailed = false
        updatePluginClock()
        setQueryQuietly(text)
        refilter(keepCursorOn: cursorID)
        if let cursorID, let index = rows.firstIndex(where: { $0.id == cursorID }) {
            setCursor(index, source: .keyboard)
        } else if cursorID != nil, !rows.isEmpty {
            setCursor(min(cursorIndex, rows.count - 1), source: .keyboard)
        }
        // 进新的一层列表回到顶；退回时游标放回原来那一行，别把它滚走
        if cursorID == nil { noteUserEdit() }
        requestPluginRows(immediately: true)
    }

    /// 停掉插件列表（面板关了也走这里）。
    func closePluginList() {
        guard pluginListID != nil else { return }
        pluginListID = nil
        pluginScopes = []
        pluginPendingCursorID = nil
        pluginGeneration += 1
        pluginDebounce?.cancel()
        pluginDebounce = nil
        pluginTimer?.invalidate()
        pluginTimer = nil
        pluginRequestStarted = nil
        pluginRequestToken += 1
        stopPluginSpinner()
        updatePluginClock()
    }

    /// 插件列表里有走的钟（世界时钟）才让 `PluginClock` 跑，退出列表、关面板就停（关面板也走 closePluginList）。
    private func updatePluginClock() {
        PluginClock.shared.setRunning(pluginListID != nil && pluginRows.contains { $0.clock != nil })
    }

    /// 问插件要当前输入的行：联网的插件打字时合并 250ms 再问（每个字都发一次请求太浪费），
    /// 不联网的（世界时钟、开发工具箱）不用等；进列表、定时刷新、清空输入时立刻问。
    private func requestPluginRows(immediately: Bool, background: Bool = false) {
        guard let id = pluginListID, let plugin = plugins.plugin(id) else { return }
        pluginRequestVisible = !background
        pluginDebounce?.cancel()
        let generation = pluginGeneration
        let text = query.trimmingCharacters(in: .whitespaces)
        let scope = pluginScope?.id
        let typing = !immediately && !background
        // 在路上的请求不再算「最新」：它回来时新的还在合并输入，不能让它把转圈收了
        if !background { pluginRequestToken += 1 }
        if typing && plugin.usesNetwork {
            // 一打字就转：合并输入的那 250ms 加上请求本身，都是用户在等
            pluginSpinnerWork?.cancel()
            pluginBusy = true
        } else if !typing {
            stopPluginSpinner()
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pluginRequestToken += 1
                let token = self.pluginRequestToken
                self.pluginRequestStarted = Date()
                self.schedulePluginSpinner()
                plugin.list(text, scope: scope) { [weak self] rows in
                    guard let self else { return }
                    if token == self.pluginRequestToken {
                        self.pluginRequestStarted = nil
                        self.stopPluginSpinner()
                    }
                    guard generation == self.pluginGeneration, self.pluginListID == id, self.pluginScope?.id == scope,
                          self.query.trimmingCharacters(in: .whitespaces) == text else { return }
                    self.setPluginRows(rows, for: text)
                }
            }
        }
        pluginDebounce = work
        let delay = immediately || !plugin.usesNetwork ? 0 : 0.25
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 插件的行回来了。换了输入（或第一份）按新内容排、游标回到默认；同一个输入的定时刷新只换数字，
    /// 游标留在原来那一行（同进程列表：回车那一瞬间游标底下不能换了一只）。nil = 出错，留着原来的。
    private func setPluginRows(_ fresh: [PluginRow]?, for text: String) {
        guard let fresh else {
            if !pluginLoaded {
                pluginLoaded = true
                pluginFailed = true
                if actionTarget == nil { refilter(keepCursorOn: nil) }
            }
            return
        }
        let sameQuery = pluginLoaded && pluginRowsQuery == text
        pluginRows = fresh
        pluginRowsQuery = text
        updatePluginClock()
        pluginLoaded = true
        pluginFailed = false
        guard actionTarget == nil else { return }
        guard sameQuery else {
            refilter(keepCursorOn: nil)
            if let pending = pluginPendingCursorID, text.isEmpty {
                pluginPendingCursorID = nil
                if let index = rows.firstIndex(where: { $0.id == pending }) { setCursor(index, source: .keyboard) }
            }
            return
        }
        let keep = selectedRow?.id
        let touched = cursorTouched
        let previous = cursor
        rows = fresh.map(SearchRow.pluginItem)
        if touched, let keep, let index = rows.firstIndex(where: { $0.id == keep }) {
            setCursor(index, source: .mouse)
        } else if !rows.isEmpty {
            setCursor(min(previous, rows.count - 1), source: .mouse, touched: touched)
        }
    }

    /// 执行插件一行的一个动作。做完面板不关的（加入 / 移出自选）重新取一次列表。
    func performPluginAction(_ action: PluginRowAction, on row: PluginRow) {
        guard let plugin = plugins.plugin(row.pluginID) else { return }
        plugin.perform(action.id, on: row, scope: pluginScope?.id) { [weak self] in
            guard let self, action.stays, self.pluginListID == row.pluginID else { return }
            if action.clearsQuery, !self.query.isEmpty {
                // 搜到了加进自选：回到自选列表，游标落在刚加的那一项（用户 2026-11-06 要的）。
                // 清空输入走 query 的 didSet：重算并立刻问插件要首页
                self.pluginPendingCursorID = SearchRow.pluginItem(row).id
                self.query = ""
                self.noteUserEdit()
            } else {
                self.requestPluginRows(immediately: true)
            }
        }
    }

    /// 采样回来了。第一份按当前输入排一次；之后只更新数字（顺序见 `processOrder`）。
    func setProcesses(_ items: [ProcessItem], members: [String: [ProcessItem]]) {
        guard inProcesses else { return }
        processItems = items
        processMembers = members
        let alive = Set(items.map(\.id) + members.values.flatMap { $0.map(\.id) })
        endingProcesses = endingProcesses.filter { alive.contains($0) }
        if !processesLoaded {
            processesLoaded = true
            refilter(keepCursorOn: nil)
            if let pending = pendingProcessRestore {
                pendingProcessRestore = nil
                if let id = pending.cursorID, let index = rows.firstIndex(where: { $0.id == id }) {
                    setCursor(index, source: .keyboard)
                }
                if let actions = pending.actions { reopenActions(actions) }
            }
            return
        }
        guard actionTarget == nil else { return }   // 在某个进程的操作列表里：回来时再刷
        let keep = selectedRow?.id
        let touched = cursorTouched
        let previous = cursor
        rows = processRows(query.trimmingCharacters(in: .whitespaces))
        if touched, let keep, let index = rows.firstIndex(where: { $0.id == keep }) {
            setCursor(index, source: .mouse)
        } else if !rows.isEmpty {
            setCursor(min(previous, rows.count - 1), source: .mouse, touched: touched)
        }
    }

    /// Tab：换排序，游标留在同一个进程上。
    func toggleProcessSort() {
        let all = ProcessSort.allCases
        processSort = all[((all.firstIndex(of: processSort) ?? 0) + 1) % all.count]
        processOrderKey = nil
        armedID = nil
        refilter(keepCursorOn: selectedRow?.id)
    }

    /// 关面板时放下「上膛」：重开时（90 秒内回到原处，输入和选中项都在）按一下回车就重启 / 关机太危险。
    /// 进程列表那一层关面板时本来就清（`closeProcesses`），主列表里的系统命令靠这里。
    func disarm() { armedID = nil }

    func markProcessEnding(_ id: String) { endingProcesses.insert(id) }
    func unmarkProcessEnding(_ id: String) { endingProcesses.remove(id) }
    func markProcessExited(_ id: String) {
        endingProcesses.remove(id)
        exitedProcesses.insert(id)
    }

    /// 这一行是不是「结束某个进程」，强不强制。进程行本身和它操作列表里的「退出 / 结束」「强制…」都算。
    func processRequest(_ row: SearchRow) -> (item: ProcessItem, force: Bool)? {
        switch row {
        case .process(let item):                       return (item, false)
        case .command(.primary, .process(let item)):   return (item, false)
        case .command(.forceQuit, .process(let item)): return (item, true)
        default:                                       return nil
        }
    }

    /// 回车两次才动手的那一下：结束进程（用户 2026-10-26：先定「只对非 App 进程确认」，用过之后改成 App 退出也确认）、
    /// 系统控制里重启 / 关机这类（`AppCommand.confirms`）。返回 true = 可以动手了；false = 这一下只是「上膛」。
    func confirmTwice(_ row: SearchRow) -> Bool {
        if armedID == row.id {
            armedID = nil
            return true
        }
        // ⌘ 数字直选、点的不是游标那一行：游标先挪过去，接着按回车确认的就是亮着的这一行
        if let index = rows.firstIndex(where: { $0.id == row.id }), index != cursor {
            setCursor(index, source: .keyboard)
        }
        armedID = row.id
        return false
    }

    /// 进程列表的行：按输入过滤（名字认拼音；命令行、端口、pid 也算），App 没命中但它名下某个进程
    /// 命中的，那个进程单独列出来。顺序见 `processOrder`。
    private func processRows(_ trimmed: String) -> [SearchRow] {
        let matched = filterProcesses(trimmed)
        let key = processSort.rawValue + "\u{1F}" + trimmed
        if processOrderKey != key {
            processOrderKey = key
            processOrder = ProcessCatalog.sorted(matched, by: processSort).map(\.id)
            exitedProcesses = []
        } else {
            let known = Set(processOrder)
            processOrder += ProcessCatalog.sorted(matched.filter { !known.contains($0.id) }, by: processSort).map(\.id)
        }
        // 还活着的取最新的数；不在了的用最后一次见到的样子、标「已退出」
        var live: [String: ProcessItem] = [:]
        for item in processItems { live[item.id] = item }
        for members in processMembers.values { for item in members where live[item.id] == nil { live[item.id] = item } }
        var out: [SearchRow] = []
        var exited = exitedProcesses
        for id in processOrder {
            if let item = live[id] {
                processLastSeen[id] = item
                out.append(.process(item))
            } else if let last = processLastSeen[id] {
                exited.insert(id)
                out.append(.process(last))
            }
        }
        if exited != exitedProcesses { exitedProcesses = exited }
        if processLastSeen.count > 4_000 {
            let keep = Set(processOrder)
            processLastSeen = processLastSeen.filter { keep.contains($0.key) }
        }
        return out
    }

    private func filterProcesses(_ trimmed: String) -> [ProcessItem] {
        guard !trimmed.isEmpty else { return processItems }
        func hits(_ items: [ProcessItem]) -> [ProcessItem] {
            let candidates = items.map { candidate(title: $0.name, url: ProcessCatalog.searchText($0), identity: $0.id) }
            return TabSearch.rank(candidates, query: trimmed).map { items[$0] }
        }
        let direct = hits(processItems)
        let matchedIDs = Set(direct.map(\.id))
        var out = direct
        for item in processItems where item.isApp && !matchedIDs.contains(item.id) {
            if let members = processMembers[item.id] { out += hits(members) }
        }
        return out
    }

    private func setQueryQuietly(_ text: String) {
        settingQueryQuietly = true
        query = text
        settingQueryQuietly = false
    }

    func hasActions(_ row: SearchRow) -> Bool { !commandRows(for: row).isEmpty }

    /// 某一行的操作列表。第一项是回车的默认动作（文件夹是默认打开方式，后面跟其他打开方式）。
    func commandRows(for target: SearchRow) -> [SearchRow] {
        let copies: [RowCommand] = [.copyURL, .copyTitle, .copyMarkdown]
        // 网页类：打开类（默认动作、换个浏览器打开）→ 拷贝类 → 删除类
        let head: [RowCommand]
        let tail: [RowCommand]
        switch target {
        case .tab:
            // 只剩一个标签不给关：浏览器窗口会跟着没（同悬停 ✕）
            let dupes: [RowCommand] = { if case .tab(let item) = target, duplicateCount(of: item) > 1 { return [.closeDuplicates] } else { return [] } }()
            // 置顶标签漂离了原始地址才给「回到置顶地址」
            let home: [RowCommand] = { if case .tab(let item) = target, pinnedHomeProvider?(item) != nil { return [.returnToPinned] } else { return [] } }()
            head = [.primary, .reloadTab] + home
            tail = copies + dupes + (canCloseTabs ? [.closeTab] : [])
        case .closed:
            head = [.primary]
            tail = copies + [.removeClosed]
        case .bookmark:
            // 不给删书签：删了找不回来，一个按键就执行的面板里误触代价太大（用户定的）
            head = [.primary]
            tail = copies
        case .history:
            head = [.primary]
            tail = copies + [.deleteHistory]
        case .folder(let folder):
            return openers.map { .opener($0, folder) }
                + [RowCommand.copyPath, .revealInFinder, .unfavorite].map { .command($0, target) }
        case .app(let app):
            // 内置命令排在「打开」后面：回车默认仍是打开，常用命令一个 ↓ 就到
            // 空现场：窗口命令没有目标窗口时直接返回空，这里只要 App 自己的命令（每行判「有没有操作」都会走到）
            let builtins = app.bundleID.map { id in
                plugins.commands(PluginContext()).filter { $0.bundleID == id }.map { SearchRow.appCommand($0, app) }
            } ?? []
            return [.command(.primary, target)] + builtins
                + ([.getInfo, .revealInFinder, .showPackageContents, .copyPath] + (isRunning(app) ? [.quitApp] : [])).map { .command($0, target) }
        // 窗口行没有二级：它本身就是「跳过去」这一个动作，App 的「退出」放这里会把整个微信退掉
        case .selection(let selection):
            return selectionOpeners.map { .selectionOpener($0, selection) }
        case .process(let item):
            // 默认动作 → 拷贝类 → 在访达中显示 → 强制（标红垫底）
            return ([.primary, .copyPID] + (item.commandLine.isEmpty ? [] : [.copyCommandLine])
                    + [.copyPath, .revealInFinder, .forceQuit]).map { .command($0, target) }
        case .calculation(let calculation, let pasteInto):
            // 拷贝结果（= 回车）→ 拷贝「算式 = 结果」→ 粘贴到打开面板前在用的 App → 接着算（拷贝类挨着，
            // 用户 2026-10-28 定的顺序）。科学计数法的结果（1.6e60）填回去算不了，不给「接着算」
            let continues = calculation.plain.contains("e") ? [] : [RowCommand.continueCalculation]
            return ([.copyResult, .copyCalculation] + (pasteInto == nil ? [] : [.pasteResult]) + continues)
                .map { .command($0, target) }
        case .pluginItem(let row):
            // 插件给的动作，原样排（插件自己把回车的那个放第一、删除类放最后）
            return row.actions.map { .pluginAction($0, row) }
        case .path:
            return [RowCommand.primary, .revealInFinder, .copyPath].map { .command($0, target) }
        case .file:
            // 打开（= 回车）→ 打开方式… → 显示类 → 拷贝类（同 App 那一行：显示类在拷贝类前面）
            return [RowCommand.primary, .openWithApp, .revealInFinder, .getInfo, .copyFile, .copyPath]
                .map { .command($0, target) }
        case .url, .action, .opener, .command, .openWith, .selectionOpener, .appCommand, .window, .pluginAction:
            return []
        }
        return head.map { .command($0, target) } + openWithRows(for: target) + tail.map { .command($0, target) }
    }

    /// 打开方式列表打了字时，常用的那份之外再从所有装着的 App 里找（用户 2026-10-31 要的，同访达「打开方式 →
    /// 其他… → 所有应用程序」）：Muxy 这类没向 Launch Services 登记能打开什么、也不在终端名单里的 App，
    /// 默认列表里没有，搜得到就能用。交过去走的还是 `NSWorkspace.open`，App 接不接由它自己。
    /// 没输入时不列：默认列表只放常用的。例外是访达选中的文件没有 App 认领（见 `refilter`），那时没输入也列。
    private func otherOpeners(for target: SearchRow, listed: [SearchRow]) -> [(row: SearchRow, app: AppEntry)] {
        let make: (OpenerApp) -> SearchRow
        switch target {
        case .folder(let folder):       make = { .opener($0, folder) }
        case .selection(let selection): make = { .selectionOpener($0, selection) }
        default: return []
        }
        let shown = Set(listed.compactMap { row -> String? in
            switch row {
            case .opener(let o, _), .selectionOpener(let o, _): return o.path
            default: return nil
            }
        })
        let own = Bundle.main.bundleIdentifier
        // 同分按常用度排（`appsByPrior`，同「应用」段有输入时）
        return appsByPrior.compactMap { app in
            guard !shown.contains(app.path), app.bundleID == nil || app.bundleID != own else { return nil }
            return (make(OpenerApp(name: app.name, url: app.url)), app)
        }
    }

    /// 「用 X 打开」：换个浏览器打开这一页，它自己所在的浏览器不列（回车开的就是它）。
    /// 只给 http(s)：chrome:// 这类页面别家打不开。
    private func openWithRows(for target: SearchRow) -> [SearchRow] {
        guard let url = target.pageURL,
              let scheme = URL(string: url)?.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let openers = webOpenerProvider?(), !openers.isEmpty else { return [] }
        let own = badgeProvider?(target).browser ?? searchBrowser
        return openers.filter { $0.bundleID != own }.map { .openWith($0, target) }
    }

    /// 面板里删了一条历史：本地先摘掉（扩展删完不会推送），游标留在原位。
    func removeHistory(url: String) {
        history.removeAll { $0.url == url }
        let keep = selectedRow?.id
        refreshInPlace(keep: keep, previousIndex: cursor)
    }

    private func candidate(title: String, url: String, identity: String? = nil,
                           name: String? = nil, alias: String? = nil, abbreviations: Bool = false) -> SearchCandidate {
        let cacheKey = title + "\u{1F}" + url + "\u{1F}" + (identity ?? "") + "\u{1F}" + (name ?? "")
            + "\u{1F}" + (alias ?? "") + (abbreviations ? "\u{1F}abbr" : "")
        if let hit = candidateCache[cacheKey] { return hit }
        let py: (full: String, initials: String)
        if let cached = pinyinCache[title] {
            py = cached
        } else {
            py = Pinyin.index(title)
            pinyinCache[title] = py
        }
        let made = SearchCandidate(title: title, url: url, pinyin: py.full, initials: py.initials,
                                   identity: identity, name: name, alias: alias, abbreviations: abbreviations)
        // 上限按「标签 + 最近关闭 + 书签 + 应用 + 历史」的量级留余量；到了整个清掉重来，
        // 别让标题不断变化的标签把它越攒越大（一条带字节键约 0.5KB）
        if candidateCache.count > 10_000 { candidateCache.removeAll(keepingCapacity: true) }
        candidateCache[cacheKey] = made
        return made
    }

    /// 「全部」模式里各段最多列这么多条（截掉的写在分组头上）；单独模式放宽到 `soloLimit`。
    static let appLimit = 4
    static let folderLimit = 4
    static let tabLimit = 8
    static let closedLimit = 5
    static let bookmarkLimit = 5
    static let historyLimit = 8
    static let soloLimit = 40

    /// 扩展回了某个查询的历史。查询已经变了就丢掉。
    func setHistory(_ items: [HistoryInfo], for query: String) {
        guard query == self.query.trimmingCharacters(in: .whitespaces) else { return }
        guard !items.isEmpty || !history.isEmpty || historyQuery != query else { return }
        history = items
        historyQuery = query
        let keep = rows.indices.contains(cursor) ? rows[cursor].id : nil
        refreshInPlace(keep: keep, previousIndex: cursor)
    }

    /// 「搜什么选了什么」的记忆（面板注入 `SearchMemory.shared`）。
    var memory: SearchMemory?
    /// 首页「推荐」的账（MRUController 接 `SuggestionStore.shared`；样例程序不接，就没有推荐）。
    var suggestions: SuggestionStore?
    /// 这一轮输入的记忆加分（身份 → 分），`refilter` 开头取一次，各段排序共用。
    private var boosts: [String: Int] = [:]

    /// 有记忆加分的往前浮、其余保持原顺序（最近关闭 / 历史本来按时间排，不按匹配分）。
    private func floatBoosted<T>(_ items: [T], identity: (T) -> String) -> [T] {
        guard !boosts.isEmpty else { return items }
        return items.enumerated().sorted { a, b in
            let x = boosts[identity(a.element)] ?? 0, y = boosts[identity(b.element)] ?? 0
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }

    private func refilter(keepCursorOn keep: String?) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        boosts = trimmed.isEmpty || actionTarget != nil ? [:] : (memory?.boosts(for: trimmed) ?? [:])
        layout = []
        defaultCursor = 0
        let next: [SearchRow]
        if inProcesses, actionTarget == nil {
            next = processRows(trimmed)
        } else if inRecentFiles, actionTarget == nil {
            next = recentFileRows(trimmed)
        } else if pluginListID != nil, actionTarget == nil {
            // 插件自己搜好、排好了；输入变了还没回来时先留着上一份（新的回来再换），不闪一下空的
            next = pluginRows.map(SearchRow.pluginItem)
        } else if let target = actionTarget {
            // 操作列表：输入过滤操作名（同样认拼音）
            let listed = commandRows(for: target)
            // 访达选中的文件没有 App 认领（.mdd 这类没人登记过的类型，Launch Services 一个都不给）时，
            // 没输入也列所有装着的 App，同访达「打开方式 → 其他…」—— 不然列表是空的（2026-11-06 用户截图）
            let unclaimed: Bool = { if case .selection = target { return listed.isEmpty } else { return false } }()
            let others = trimmed.isEmpty && !unclaimed ? [] : otherOpeners(for: target, listed: listed)
            let all = listed + others.map(\.row)
            let candidates = listed.map { row -> SearchCandidate in
                // 内置命令带着别名过滤（二级里打「end」也要能找到「结束当前会话」）
                if case .appCommand(let command, let app) = row { return commandCandidate(command, app) }
                return candidate(title: row.displayTitle, url: "")
            } + others.map { app in
                // 只比名字（显示名、英文原名、访达注释）：带上 bundle id 的话打「com」所有 App 都命中
                candidate(title: [app.app.name, app.app.comment].compactMap { $0 }.joined(separator: " "), url: "",
                          identity: app.app.path, name: app.app.name, alias: app.app.alternateName, abbreviations: true)
            }
            // 同分时列表里本来就有的排前；别的 App 最多列 soloLimit 个（打一个字母能命中上百个）
            var extra = 0
            next = TabSearch.rank(candidates, query: trimmed).compactMap { index in
                guard index >= listed.count else { return all[index] }
                extra += 1
                return extra <= Self.soloLimit ? all[index] : nil
            }
        } else {
            next = mode == .all ? allRows(trimmed) : modeRows(mode, trimmed)
        }
        rows = next

        if let keep, let index = rows.firstIndex(where: { $0.id == keep }) {
            setCursor(index, source: .keyboard)
        } else {
            setCursor(rows.indices.contains(defaultCursor) ? defaultCursor : 0, source: .keyboard, touched: false)
        }
    }

    /// 没输入时当前那一项放第二行（用户 2026-09-29 定的）：第一行就是上一个，选中它、⌘1 也给它；
    /// ⌘↩ 拷当前网址这类操作按一下 ↓ 就到。浏览器内当前标签本来在第一行，等于和上一个对调；
    /// 跨浏览器按时间合表，别的浏览器刚用过的标签可能排在它前面，一样挪到第二行。
    private func placingCurrentSecond(_ rows: [SearchRow]) -> [SearchRow] {
        guard rows.count > 1, let current = currentID,
              let index = rows.firstIndex(where: { $0.id == current }), index != 1 else { return rows }
        var rows = rows
        rows.insert(rows.remove(at: index), at: 1)
        return rows
    }

    /// 单独模式的行（也给「全部」没输入时按设置借用）。
    private func modeRows(_ mode: SearchMode, _ trimmed: String) -> [SearchRow] {
        var next: [SearchRow] = []
        switch mode {
        case .all:
            break
        case .tabs:
            let liveCandidates = all.map { candidate(title: $0.tab.title, url: $0.tab.url) }
            next = TabSearch.rank(liveCandidates, query: query, boosts: boosts).map { .tab(all[$0]) }
            if trimmed.isEmpty { next = placingCurrentSecond(next) }
        case .actions:
            // 对当前输入的操作。没输入就没有可操作的，列表留空、视图给提示。
            if !trimmed.isEmpty { next = actionRows(trimmed) }
        case .history:
            // 历史记录由扩展按输入实时查（空串 = 最近访问的），helper 不再做二次匹配
            if historyQuery == trimmed {
                var seen = Set<String>()
                for h in floatBoosted(history, identity: \.url) where !seen.contains(Self.historyDedupeKey(h)) {
                    seen.insert(Self.historyDedupeKey(h))
                    next.append(.history(h))
                    if next.count == Self.soloLimit { break }
                }
            }
        case .bookmarks:
            let candidates = bookmarks.map { candidate(title: $0.title, url: $0.url) }
            var seen = Set<String>()
            for index in TabSearch.rank(candidates, query: trimmed, boosts: boosts) {
                let bm = bookmarks[index]
                guard !seen.contains(bm.url) else { continue }
                seen.insert(bm.url)
                next.append(.bookmark(bm))
                if next.count == Self.soloLimit { break }
            }
        case .closed:
            let candidates = closed.map { candidate(title: $0.title, url: $0.url) }
            next = floatBoosted(TabSearch.rank(candidates, query: trimmed)
                .map { closed[$0] }
                .sorted { $0.closedAt > $1.closedAt }, identity: \.url)
                .prefix(Self.soloLimit)
                .map { .closed($0) }
        case .folders:
            let candidates = folders.map { candidate(title: $0.name, url: $0.path) }
            next = TabSearch.rank(candidates, query: trimmed, boosts: boosts).prefix(Self.soloLimit).map { .folder(folders[$0]) }
        case .apps:
            // 只列 App 和 App 里的窗口；插件、「打开方式…」在「全部」里找（用户 2026-11-23 定的：一个模式只列一类）
            next = Array(appAndWindowHits(trimmed).prefix(Self.soloLimit))
        }
        return next
    }

    /// 历史记录去重口径：同一域名下标题一样的算一条（论坛帖子的不同页码、带锚点的
    /// 同一页在历史里是一串不同网址，列出来五条一模一样的行，用户截图指出的）。
    /// 没标题的退回按网址。
    private static func historyDedupeKey(_ h: HistoryInfo) -> String {
        guard !h.title.isEmpty, let host = URL(string: h.url)?.host else { return h.url }
        return host + "|" + h.title
    }

    /// 「搜索」模式的行：搜索引擎 + 站内搜索。`searchBrowser` 为 nil（一个浏览器都没连着、默认浏览器
    /// 也没装过扩展）时不列搜索引擎那行：用的是浏览器自己设的引擎，拿不到；站内搜索交给默认浏览器。
    private func actionRows(_ text: String) -> [SearchRow] {
        (searchBrowser == nil ? [] : [.action(.webSearch(text))]) + siteSearches.map { .action(.siteSearch($0, text)) }
    }

    /// 「全部」模式：最佳匹配、应用、活标签、最近关闭、书签、历史各几条，再加「操作」段。
    private func allRows(_ trimmed: String) -> [SearchRow] {
        // 没输入：按设置列一种内容（默认标签的 MRU），列表空着也行
        if trimmed.isEmpty {
            let rows: [SearchRow]
            let kind: SearchSectionKind?
            let context = finderContextRows
            if allEmptyContent == .recent {
                let recentRows = placingCurrentSecond(recent)
                let suggested = context + suggestionRows(above: recentRows, limit: SuggestionStore.limit - context.count)
                guard !suggested.isEmpty else {
                    if !recentRows.isEmpty { layout = [SectionSpec(kind: .recent, count: recentRows.count)] }
                    return recentRows
                }
                // 推出来的从「最近使用」里挪上来（行的 id 在一张表里只能出现一次）
                let lifted = Set(suggested.map(\.id))
                let rest = recentRows.filter { !lifted.contains($0.id) }
                layout = [SectionSpec(kind: .suggested, count: suggested.count)]
                    + (rest.isEmpty ? [] : [SectionSpec(kind: .recent, count: rest.count)])
                // 回车默认回到上一个（「最近使用」第一行）；访达在前台时默认选中「打开方式…」
                defaultCursor = rest.isEmpty || !context.isEmpty ? 0 : suggested.count
                return suggested + rest
            } else if let content = allEmptyContent.mode {
                rows = modeRows(content, "")
                kind = SearchSectionKind(content: content)
            } else {
                rows = []
                kind = nil
            }
            if let kind, !rows.isEmpty {
                layout = [SectionSpec(kind: kind, count: rows.count)]
            }
            if !context.isEmpty {
                layout = [SectionSpec(kind: .suggested, count: context.count)] + layout
            }
            return context + rows
        }

        // 各段先拿全量命中（段内排好序），最后统一截断：截掉几条要写在分组头上，
        // 「最佳匹配」也得在截断前挑。
        let appHits = appAndWindowHits(trimmed)
        let builtinHits = commandHits(trimmed)
        // 输入像网址时「操作」段是「在新标签打开」那几行，「打开方式…」并进去（同一种段只能有一个）
        let urlTarget = TabSearch.urlCandidate(trimmed)
        let front = frontSections(appHits, commands: builtinHits, limit: Self.appLimit, query: trimmed,
                                  opsInline: urlTarget == nil)
        // 收藏的文件夹（用户 2026-11-23 要的：原来只有 ⇥ 到「文件夹」才搜得到）
        var folderHits = TabSearch.rank(folders.map(allFolderCandidate), query: trimmed, boosts: boosts)
            .map { SearchRow.folder(folders[$0]) }
        let liveCandidates = all.map { candidate(title: $0.tab.title, url: $0.tab.url) }
        var liveOrder = TabSearch.rank(liveCandidates, query: trimmed, boosts: boosts)
        // 输入像网址：开着的同站标签提到标签段最前（回车切过去），没有就让「在新标签打开」排最前
        let sitePrefix = TabSearch.sitePrefix(forQuery: trimmed)
        var siteOpen = false
        if let sitePrefix {
            let onSite = liveOrder.filter { TabSearch.sameSite(all[$0].tab.url, as: sitePrefix) }
            siteOpen = !onSite.isEmpty
            if siteOpen {
                let first = Set(onSite)
                liveOrder = onSite + liveOrder.filter { !first.contains($0) }
            }
        }
        var liveHits = liveOrder.map { SearchRow.tab(all[$0]) }

        // 已关闭：按关闭时间倒序；和活标签同网址的不列（它已经开着，切过去就是）
        let liveURLs = Set(all.map(\.tab.url))
        let closedCandidates = closed.map { candidate(title: $0.title, url: $0.url) }
        let closedMatched = floatBoosted(TabSearch.rank(closedCandidates, query: trimmed)
            .map { closed[$0] }
            .filter { !liveURLs.contains($0.url) }
            .sorted { $0.closedAt > $1.closedAt }, identity: \.url)
        var closedHits = closedMatched.map { SearchRow.closed($0) }

        // 书签：按得分排，开着的和已关闭里有的不重复列；同网址收在多个文件夹里只列第一个
        var taken = liveURLs.union(closedMatched.map(\.url))
        let bookmarkCandidates = bookmarks.map { candidate(title: $0.title, url: $0.url) }
        var bookmarkHits: [SearchRow] = []
        for index in TabSearch.rank(bookmarkCandidates, query: trimmed, boosts: boosts) {
            let bm = bookmarks[index]
            guard !taken.contains(bm.url) else { continue }
            taken.insert(bm.url)
            bookmarkHits.append(.bookmark(bm))
        }

        // 历史：Chrome 自己匹配、按最近访问排；和上面几段同网址的不重复列
        var historyHits: [SearchRow] = []
        if historyQuery == trimmed {
            var seenTitles = Set<String>()
            for h in floatBoosted(history, identity: \.url) {
                let dedupe = Self.historyDedupeKey(h)
                guard !taken.contains(h.url), !seenTitles.contains(dedupe) else { continue }
                taken.insert(h.url)
                seenTitles.insert(dedupe)
                historyHits.append(.history(h))
            }
        }

        // 「最佳匹配」（2026-09-27 用户要的，Spotlight 的 Top Hit）：段的顺序是固定的，
        // 标题完全命中的书签会排在一串只有网址沾边的标签后面。各段段首（段内已排好）
        // 比一次分，最高的那条比现在排最前的那条分高，就单独提到最前；同分不动。
        // 只比段首：历史段按最近访问排，拿它段里第 5 条出来会让人看不懂为什么是它。
        // 输入像网址时不挑：回车落点已经定了（开着的同站标签，或「在新标签打开」）。
        // 有开着的标签命中时，最近关闭 / 书签 / 历史不参与（2026-10-27 用户截图）：它们回车是新开一个标签，
        // 从这里打开过的又攒了记忆分，越点越靠前，打「mack」每回车一次就多一个重复的 MacKed。
        // 精准叫出了某个插件的命令（或「打开方式…」）时不挑：它那段排在最前，回车就是它（见 `frontSections`）
        // 插件 / 应用 / 操作这几段拿排在最前那段的段首来比（打「cen」时是「居中」）：只比 App 的话，标题里带
        // 「cen」的标签会被挑到它前面。这几段本来就排在其他段前面，所以它们自己永远不会被提走
        //（在场时就是 `leaders.first`）。
        var topHit = pathHit.map(SearchRow.path)
        if topHit == nil && sitePrefix == nil && !builtinHits.contains(where: { calledByName($0, trimmed) }) {
            let contenders = liveHits.isEmpty
                ? [front.rows, folderHits, liveHits, closedHits, bookmarkHits, historyHits]
                : [front.rows, folderHits, liveHits]
            let leaders = contenders.enumerated()
                .compactMap { group, rows -> (group: Int, row: SearchRow, score: Int)? in
                    guard let row = rows.first, let score = score(of: row, query: trimmed) else { return nil }
                    return (group, row, score)
                }
            if let first = leaders.first {
                var best = first
                for leader in leaders where leader.score > best.score { best = leader }
                if best.score > first.score {
                    topHit = best.row
                    switch best.group {
                    case 1: folderHits.removeFirst()
                    case 2: liveHits.removeFirst()
                    case 3: closedHits.removeFirst()
                    case 4: bookmarkHits.removeFirst()
                    default: historyHits.removeFirst()
                    }
                }
            }
        }

        // 截断（用户 2026-09-27 要的）：标签命中二十个时后面的书签、历史、操作全被挤到底。
        // 每段有上限，截掉的写在分组头上「还有 N 条 ⇥」，Tab 进那一类看全部。
        var specs: [SectionSpec] = []
        var body: [SearchRow] = []
        func cut(_ kind: SearchSectionKind, _ hits: [SearchRow], _ limit: Int, countKnown: Bool = true) {
            let shown = hits.prefix(limit)
            guard !shown.isEmpty else { return }
            let hidden = hits.count - shown.count
            specs.append(SectionSpec(kind: kind, count: shown.count,
                                     hidden: countKnown ? hidden : 0, moreUnknown: !countKnown && hidden > 0))
            body += shown
        }
        // 「操作」段是「在新标签打开」（+「在当前标签打开」），输入像网址才有（2026-09-30 用户定的）：同站没开着 → 最前，
        // 回车直接开（常去的站历史里一串帖子，垫底的话回车开的是某个帖子不是首页）；同站开着 →
        // 紧跟标签段，标签在前、回车切过去不开重复的，⌘ 数字还够得着新开。
        // 有当前标签时下面再跟一行「在当前标签打开」（2026-10-09 用户要的）；回车默认仍是新标签。
        // 别的 App 前台按 ⌥Space 没有当前标签，就没有这一行。
        func placeURL() {
            guard let url = urlTarget else { return }
            var rows: [SearchRow] = [.url(url, into: nil)]
            if let currentID, let current = all.first(where: { $0.id == currentID }) {
                rows.append(.url(url, into: current))
            }
            rows += front.opsInline ? [] : front.ops
            specs.append(SectionSpec(kind: .ops, count: rows.count))
            body += rows
        }
        // 插件的「直接结果」（计算器：输入是一道算式时结果排最前、默认选中，回车拷贝，2026-10-28 用户要的）；
        // 下面的照常列
        let instant = plugins.instantRows(trimmed, pluginContext)
        if !instant.isEmpty {
            specs.append(SectionSpec(kind: .calc, count: instant.count))
            body += instant
        }
        if sitePrefix != nil && !siteOpen { placeURL() }

        if let topHit { cut(.top, [topHit], 1) }
        for section in front.ordered {
            specs.append(SectionSpec(kind: section.kind, count: section.rows.count,
                                     hidden: section.kind == .apps ? appHits.count - front.shownApps : 0))
            body += section.rows
        }
        cut(.folders, folderHits, Self.folderLimit)
        cut(.tabs, liveHits, Self.tabLimit)
        if siteOpen { placeURL() }
        cut(.closed, closedHits, Self.closedLimit)
        cut(.bookmarks, bookmarkHits, Self.bookmarkLimit)
        // 历史只拿到扩展回的前 20 条，截掉的「还有几条」不是真数，只说「更多」
        cut(.history, historyHits, Self.historyLimit, countKnown: false)
        // 「搜索」段：搜索引擎 + 站内搜索，有输入就一直在、永远垫底（2026-09-27 用户截图：搜「张雪」
        // 只命中一条历史，想上网搜却没有入口）。输入像网址时也不跟着「在新标签打开」上去 ——
        // 域名没必要搜（2026-09-30 用户截图）。一条都没命中时只有这一段。
        let searches = actionRows(trimmed)
        specs.append(SectionSpec(kind: .search, count: searches.count))
        body += searches

        layout = specs
        return body
    }

    /// 「最近使用」前面这几行不推：回车回到上一个的就是它们，推了等于重复。
    static let suggestionSkipsRecent = 5

    /// 访达在前台时首页第一行的「打开方式…」，默认选中：再敲一次回车就进打开方式列表选 App（2026-11-04
    /// 用户要的）。对象是选中项，没选就是当前窗口的文件夹，副标题在预读到之后写上名字。占「推荐」的一个位置。
    private var finderContextRows: [SearchRow] {
        finderFront ? [.appCommand(OpenWithCommand.command(selection: finderSelection), nil)] : []
    }

    /// 首页「推荐」那几行（最多 `SuggestionStore.limit` 条）：按推荐分从高到低，把账上的身份认回此刻
    /// 能打开的一行 —— 在「最近使用」里的用那一行（随后从那里挪上来），App 要还装着、文件夹要还收藏着、
    /// 网页开着就切过去、没开着照最近关闭或历史那样新开。当前那一项、「最近使用」最前面几行不推。
    private func suggestionRows(above recentRows: [SearchRow], limit: Int = SuggestionStore.limit) -> [SearchRow] {
        guard limit > 0, let ranked = suggestions?.ranked(), !ranked.isEmpty else { return [] }
        let skipped = Set(recentRows.prefix(Self.suggestionSkipsRecent).map(\.id) + [currentID].compactMap { $0 })
        var closedByURL: [String: ClosedTab]?
        var out: [SearchRow] = []
        var taken = Set<String>()
        for record in ranked {
            let row: SearchRow?
            switch record.kind {
            case .app:
                row = recentRows.first { if case .app(let a) = $0 { return a.path == record.identity } else { return false } }
                    ?? apps.first { $0.path == record.identity }.map { .app($0) }
            case .web:
                if let open = recentRows.first(where: { $0.pageURL == record.identity && { if case .tab = $0 { return true } else { return false } }($0) })
                    ?? all.first(where: { $0.tab.url == record.identity }).map({ SearchRow.tab($0) }) {
                    row = open
                } else if let entry = {
                    if closedByURL == nil {
                        // 最近关闭有上千条，按网址建一次表（按时间倒序，同网址留最近关的）
                        var table: [String: ClosedTab] = [:]
                        for entry in closed where table[entry.url] == nil { table[entry.url] = entry }
                        closedByURL = table
                    }
                    return closedByURL?[record.identity]
                }() {
                    row = .closed(entry)
                } else {
                    row = .history(HistoryInfo(title: record.title.isEmpty ? record.identity : record.title,
                                               url: record.identity, lastVisitTime: record.last * 1000))
                }
            case .folder:
                row = folders.first { $0.path == record.identity }.map { .folder($0) }
            case .command:
                row = nil   // 内置命令不推（老账里可能还有，见 `SearchRow.suggestionEntry`）
            }
            guard let row, !skipped.contains(row.id), !taken.contains(row.id) else { continue }
            taken.insert(row.id)
            out.append(row)
            if out.count == limit { break }
        }
        return out
    }

    /// 此刻能用的命令：开着的插件给的（装了的 App 的，同一个 bundle id 装了两份只算第一份；系统命令；
    /// 前台 App 的窗口命令），加访达在前台时的「打开方式…」（核心功能，不是插件）。
    private func availableCommands() -> [(command: AppCommand, app: AppEntry?)] {
        let commands = plugins.commands(pluginContext)
        var table: [String: [AppCommand]] = [:]
        for command in commands { if let id = command.bundleID { table[id, default: []].append(command) } }
        var pairs: [(command: AppCommand, app: AppEntry?)] = []
        var seen = Set<String>()
        for app in apps {
            guard let id = app.bundleID, let owned = table[id], !seen.contains(id) else { continue }
            seen.insert(id)
            pairs += owned.map { ($0, app) }
        }
        // 系统命令不看装没装（窗口命令看打开面板时前台是谁，插件自己判过了）
        pairs += (commands.filter { $0.bundleID == nil }
                  + (finderFront ? [OpenWithCommand.command(selection: finderSelection)] : [])).map { ($0, nil) }
        return pairs
    }

    /// 有输入时命中的内置命令，按得分排。
    /// 不输入时一条都不列：命令只在找它的时候出现（一级别变成 Raycast 那样满屏命令）。
    private func commandHits(_ trimmed: String) -> [SearchRow] {
        guard !trimmed.isEmpty else { return [] }
        let pairs = availableCommands()
        let candidates = pairs.map { commandCandidate($0.command, $0.app) }
        let order = TabSearch.rank(candidates, query: trimmed, boosts: boosts)
        // 模糊命中只在一条都没严格命中时留（打错字找命令）。命令就十几条，严格命中不到 3 条是常事，模糊那遍
        // 几乎每次都跑：打「cen」会把「结束当前会话」（current）带进「插件」段，段又排在「应用」前面，很怪
        let strict = order.filter { TabSearch.score(candidates[$0], query: trimmed) != nil }
        return (strict.isEmpty ? order : strict).map { SearchRow.appCommand(pairs[$0].command, pairs[$0].app) }
    }

    /// 命令名进标题（认拼音）；另一种语言的名字、别名、用户设的关键词是别名，和标题同档（同 App 的英文原名）：
    /// 中文界面打「cen」时「居中」靠 Center 拿开头的 8 分，原来放在「网址」栏只有 2 分，
    /// 和 bundle id 里带 tencent 的微信、QQ 一样（用户 2026-11-23 报的）。App 名留在「网址」栏：
    /// 打「amp」时 App 下面跟出它的命令就够了。一级和二级的过滤共用这一份。
    private func commandCandidate(_ command: AppCommand, _ app: AppEntry?) -> SearchCandidate {
        candidate(title: command.title,
                  url: [app?.name, app?.alternateName].compactMap { $0 }.joined(separator: " "),
                  identity: "appcmd:" + command.id,
                  alias: (command.keywords + commandKeywords(command.id)).joined(separator: " "))
    }

    /// 「全部」打字时排在最前的几段：插件、应用、操作（「打开方式…」）。
    private struct FrontSections {
        /// App 和 App 里的窗口
        let apps: [SearchRow]
        /// 插件给的：窗口命令、结束进程、最近文件、锁屏、App 命令、JS 插件的列表入口
        let plugins: [SearchRow]
        /// 「打开方式…」：核心功能、不归插件（设置里它在「搜索面板」页，不在「插件」组）
        let ops: [SearchRow]
        /// false：输入像网址，「打开方式…」并进「在新标签打开」那个「操作」段，这里不单独摆
        let opsInline: Bool
        /// 段的先后
        let order: [SearchSectionKind]
        /// 列出来的 App 行数（算「还有 N 条」）
        let shownApps: Int

        /// 按摆放顺序的段，空的不算。
        var ordered: [(kind: SearchSectionKind, rows: [SearchRow])] {
            order.compactMap { kind in
                let rows: [SearchRow]
                switch kind {
                case .apps:    rows = apps
                case .plugins: rows = plugins
                default:       rows = opsInline ? ops : []
                }
                return rows.isEmpty ? nil : (kind, rows)
            }
        }
        var rows: [SearchRow] { ordered.flatMap(\.rows) }
    }

    /// 插件给的都进「插件」段，App 自己的命令也是（副标题写 App 名，一眼看得出是谁的；用户 2026-11-23 定的，
    /// 原来跟在 App 下面）；「打开方式…」进「操作」段。几段谁在前：
    /// - 精准叫出来的（`TabSearch.callsByName`：打「打开」「open」，不是「方式」）排在它那段最前（2026-11-06）。
    ///   叫的是它自己的名字、或者用户给它设的关键词 → 那段在最前（打「天气」要的是天气插件，不是系统的「天气」App）；
    ///   名字精准命中的 App → 「应用」段其次；只是内置别名命中 → 再其次（打「活动监视器」要的是那个 App，
    ///   不是把它当别名的「结束进程…」）。
    /// - 都没被叫中：比段首的分（打「cen」时「居中」靠 Center 开头 8 分，压过 bundle id 里带 tencent 的微信 2 分）；
    ///   同分「应用」在前。
    private func frontSections(_ appHits: [SearchRow], commands: [SearchRow], limit: Int,
                               query: String, opsInline: Bool) -> FrontSections {
        let called = commands.filter { calledByName($0, query) }
        let byOwnName = called.filter { calledByOwnName($0, query) }
        let byAlias = called.filter { !calledByOwnName($0, query) }
        let calledIDs = Set(called.map(\.id))
        let ordered = byOwnName + byAlias + commands.filter { !calledIDs.contains($0.id) }
        let isOps: (SearchRow) -> Bool = { row in
            if case .appCommand(let command, _) = row, case .openWith = command.action { return true }
            return false
        }
        let plugins = ordered.filter { !isOps($0) }
        let ops = ordered.filter(isOps)
        // 有命令被叫中时，名字也精准命中的 App 排在「应用」段最前
        let lead = called.isEmpty ? [] : Array(appHits.filter { calledByName($0, query) }.prefix(limit))
        let leadIDs = Set(lead.map(\.id))
        let apps = lead + Array(appHits.filter { !leadIDs.contains($0.id) }.prefix(limit - lead.count))

        // 段的先后：先比「怎么被叫中的」，再比段首的分，再按 应用 → 插件 → 操作
        func rank(_ kind: SearchSectionKind, _ rows: [SearchRow]) -> (tier: Int, score: Int) {
            guard let first = rows.first else { return (-1, 0) }
            let tier: Int
            if kind == .apps {
                tier = rows.contains { calledByName($0, query) } ? 2 : 0
            } else {
                tier = calledByOwnName(first, query) ? 3 : calledByName(first, query) ? 1 : 0
            }
            // 模糊命中的严格得分是 nil，当最低
            return (tier, score(of: first, query: query) ?? 0)
        }
        let candidates: [(kind: SearchSectionKind, rank: (tier: Int, score: Int))] =
            [(.apps, rank(.apps, apps)), (.plugins, rank(.plugins, plugins)), (.ops, rank(.ops, opsInline ? ops : []))]
        let order = candidates.enumerated().sorted { a, b in
            if a.element.rank.tier != b.element.rank.tier { return a.element.rank.tier > b.element.rank.tier }
            if a.element.rank.score != b.element.rank.score { return a.element.rank.score > b.element.rank.score }
            return a.offset < b.offset
        }.map(\.element.kind)
        return FrontSections(apps: apps, plugins: plugins, ops: ops, opsInline: opsInline, order: order,
                             shownApps: apps.count)
    }

    /// 这一行是不是被输入精准叫出了名字：命令看标题和别名，App 看名字和英文原名（不看访达注释和 bundle id）。
    private func calledByName(_ row: SearchRow, _ query: String) -> Bool {
        switch row {
        case .appCommand(let command, _):
            return TabSearch.callsByName(query, names: [command.title] + command.keywords + commandKeywords(command.id))
        case .app(let app):
            return TabSearch.callsByName(query, names: [app.name] + [app.alternateName].compactMap { $0 })
        default:
            return false
        }
    }

    /// 命令是被自己的名字、或者用户设的关键词叫中的（不算内置别名）：这种排在同名 App 前面。
    private func calledByOwnName(_ row: SearchRow, _ query: String) -> Bool {
        guard case .appCommand(let command, _) = row else { return false }
        return TabSearch.callsByName(query, names: [command.title] + commandKeywords(command.id))
    }

    /// 「应用」段：App 和 App 里的具体窗口一起按得分排（打「豌豆」时小程序和同名的 App 比分），
    /// 同分 App 在前。没输入时只列 App（窗口只在找它的时候出现）。
    private func appAndWindowHits(_ trimmed: String) -> [SearchRow] {
        // 有输入时同分先看常用度（`AppRanking.byPrior`），没输入按 `apps` 原来的顺序（最近用过的在前）
        let source = trimmed.isEmpty ? apps : appsByPrior
        let appScored = TabSearch.rankScored(source.map { appCandidate($0) }, query: trimmed, boosts: boosts)
            .map { (row: SearchRow.app(source[$0.index]), score: $0.score) }
        guard !trimmed.isEmpty, !windows.isEmpty else { return appScored.map(\.row) }
        let windowScored = TabSearch.rankScored(windows.map { windowCandidate($0) }, query: trimmed, boosts: boosts)
            .map { (row: SearchRow.window(windows[$0.index]), score: $0.score) }
        var merged: [SearchRow] = []
        var i = 0, j = 0
        while i < appScored.count || j < windowScored.count {
            if j >= windowScored.count || (i < appScored.count && appScored[i].score >= windowScored[j].score) {
                merged.append(appScored[i].row); i += 1
            } else {
                merged.append(windowScored[j].row); j += 1
            }
        }
        return merged
    }

    /// 窗口行：标题是小程序名 / 聊天名（认拼音）；「网址」栏放类型和 App 名，打「小程序」列出开着的
    /// 小程序，打「微信」连聊天窗口一起出来。
    private func windowCandidate(_ window: AppWindow) -> SearchCandidate {
        let kindWords: String
        switch window.kind {
        case .miniProgram: kindWords = "小程序 mini program"
        case .chat:        kindWords = "聊天 chat"
        case .other:       kindWords = ""
        }
        return candidate(title: window.title, url: kindWords + " 微信 WeChat", identity: window.id)
    }

    private func appCandidate(_ app: AppEntry) -> SearchCandidate {
        // 英文原名是别名、和显示名同档（打 photo 找「照片」）；bundle id 放进「网址」栏，得分低于名字命中
        // 访达注释拼进标题一起匹配（和显示名同档、也认拼音）：名字古怪的 App 靠它起个好认的名字
        // 网页应用的网站域名也放进「网址」栏：打 v2ex.com 能找到 V2EX 这个网页应用
        candidate(title: [app.name, app.comment].compactMap { $0 }.joined(separator: " "),
                  url: [app.bundleID, app.webApp.flatMap { URL(string: $0.url)?.host }].compactMap { $0 }
                      .joined(separator: " "),
                  identity: app.path, name: app.name, alias: app.alternateName, abbreviations: true)
    }

    /// 「全部」里文件夹只比名字：路径里的 Documents、Dev 会让一串项目文件夹全命中，把标签挤下去。
    /// 「文件夹」模式照旧连路径一起比（只有文件夹，打上一级目录名找一组正好）。记忆按路径记，两边同一本账。
    private func allFolderCandidate(_ folder: FavoriteFolder) -> SearchCandidate {
        candidate(title: folder.name, url: "", identity: folder.path)
    }

    /// 某一行对当前输入的得分（「最佳匹配」跨段比分、前面几段谁在前）。
    private func score(of row: SearchRow, query: String) -> Int? {
        let c: SearchCandidate
        switch row {
        case .app(let a):        c = appCandidate(a)
        case .window(let w):     c = windowCandidate(w)
        case .appCommand(let command, let app): c = commandCandidate(command, app)
        case .folder(let f):     c = allFolderCandidate(f)
        case .tab(let item):     c = candidate(title: item.tab.title, url: item.tab.url)
        case .closed(let entry): c = candidate(title: entry.title, url: entry.url)
        case .bookmark(let bm):  c = candidate(title: bm.title, url: bm.url)
        case .history(let h):    c = candidate(title: h.title, url: h.url)
        default:                 return nil
        }
        return TabSearch.score(c, query: query, boosts: boosts)
    }

    /// ↑↓ 移动游标，到头回绕（用户 2026-09-26 点名：到底就按不动太别扭）。
    /// 和切换器浮层的「越界不动」不同：那边是按住修饰键循环、方向键是辅助；
    /// 这里方向键就是主导航，列表短的时候回绕比撞墙顺手。
    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let next = (cursor + delta + rows.count) % rows.count
        setCursor(next, source: .keyboard)
    }

    /// 某一行的高度（见 `searchRowHeight`）。
    func rowHeight(at index: Int) -> CGFloat {
        rows.indices.contains(index) ? searchRowHeight(rows[index], compact: actionTarget != nil) : kSearchRowHeight
    }

    /// 列表区需要的内容高度（不含输入框和底栏），面板据此定高、超过上限就滚动。
    var contentHeight: CGFloat {
        guard !rows.isEmpty else { return kSearchRowHeight + kSearchListInset * 2 }
        return layoutWalk { _, _, _, _ in }
    }

    /// 某一行在列表内容里的位置：行顶的 y（含列表内边距），以及它是不是段里第一行、
    /// 所在段有没有吸顶的分组头。键盘滚动定位用。
    func placement(of index: Int) -> (top: CGFloat, first: Bool, titled: Bool)? {
        var found: (top: CGFloat, first: Bool, titled: Bool)?
        _ = layoutWalk { i, top, first, titled in
            if i == index { found = (top, first, titled) }
        }
        return found
    }

    /// 列表的版面：每段依次是分组头、行（行间 `kSearchRowSpacing`）、到下一段的空档。
    /// 返回总高度。视图（`TabSearchView` 的 Section 结构）按同一组常量画，
    /// `contentHeight` 和键盘滚动定位都从这里取 —— 三处不一致，面板底部就裁掉半行、
    /// 滚动就停错位置。
    private func layoutWalk(_ visit: (_ index: Int, _ top: CGFloat, _ first: Bool, _ titled: Bool) -> Void) -> CGFloat {
        let sections = self.sections
        var y = kSearchListInset
        for (position, section) in sections.enumerated() {
            if section.title != nil { y += kSearchStickyHeaderHeight }
            for index in section.range {
                let first = index == section.range.lowerBound
                if !first { y += kSearchRowSpacing }
                visit(index, y, first, section.title != nil)
                y += rowHeight(at: index)
            }
            if position + 1 < sections.count { y += searchSectionGap(before: sections[position + 1]) }
        }
        return y + kSearchListInset
    }
}

// MARK: - 尺寸

private let kSearchPanelWidth: CGFloat = 680
private let kSearchFieldHeight: CGFloat = 54
/// 主列表的行：标题 + 域名两行。不压（2026-09-27 评估过）：网页标题长、同站标签标题相近，
/// 认标签靠第二行的域名；中文字形也比英文更吃行距，压到 40 就挤。
private let kSearchRowHeight: CGFloat = 44
/// ⌘↩ 操作列表的行：只有动作名，本质是菜单，单行紧凑。
private let kSearchCompactRowHeight: CGFloat = 34
/// 计算结果那一行：小字算式 + 26pt 的结果，比普通行高 20（照 Spotlight，用户 2026-10-28 从四套示意图里选的 C）。
private let kSearchCalcRowHeight: CGFloat = 64
/// 计算结果那一行画「计算器」的图标。
private let kCalculatorAppPath = "/System/Applications/Calculator.app"

/// 一行多高：操作列表是紧凑单行，计算结果那一行加高，其余是两行。视图和版面（`layoutWalk`）都从这里取，
/// 两边不一致的话面板底部裁掉半行、键盘滚动停错位置。
private func searchRowHeight(_ row: SearchRow, compact: Bool) -> CGFloat {
    if compact { return kSearchCompactRowHeight }
    if case .calculation = row { return kSearchCalcRowHeight }
    return kSearchRowHeight
}
/// 选中底的圆角 = 面板圆角 14 − 列表内边距 6：同心圆角（Liquid Glass 的基本规则），
/// 不同心时选中底的四角和面板的四角看着是两套东西。
private let kSearchHighlightRadius: CGFloat = 8
private let kSearchRowSpacing: CGFloat = 1
private let kSearchListInset: CGFloat = 6
/// 一屏最多显示的行数，超出滚动。
private let kSearchVisibleRows = 10
/// ⌘ 数字直选的行数（⌘1–⌘9）。
let kSearchQuickPickCount = 9
/// 行 favicon 的边长。输入框里的放大镜占同样宽的格子、用同样的间距，
/// 这样占位文字和下面的标题落在同一条竖线上（同切换器列表分组头那条约定）。
private let kSearchRowIconSize: CGFloat = 22
/// 行首图标右下角的浏览器角标（网页类的行）。
private let kSearchBrowserBadgeSize: CGFloat = 13
private let kSearchIconGap: CGFloat = 10
private let kSearchRowInset: CGFloat = 10
/// 分组头：照 Raycast，就是一行小字，没有分隔线（用户 2026-09-26 拿 Raycast 对比后定的）。
/// 高度 = 字行 + 下空档；吸顶时它就是视口最上面那条带子的高度（`PinnedHeaderClip` 按它裁行）。
private let kSearchSectionHeaderHeight: CGFloat = 20
private let kSearchSectionRuleSpace: CGFloat = 4
private let kSearchStickyHeaderHeight = kSearchSectionHeaderHeight + kSearchSectionRuleSpace
/// 分组头和上一段最后一行之间的空档，不留的话两段挤成一坨（用户反馈）。
/// 放在上一段的末尾而不是分组头的上边距里：头吸顶时整个头（含边距）都钉在顶上，
/// 上边距会变成顶上一条空白。第一段前面没有上一段，自然不留。
private let kSearchSectionTopSpace: CGFloat = 12

/// 两段之间的空档：下一段有分组头就留 `kSearchSectionTopSpace`，没有（网址直达那一行）就是普通行距。
private func searchSectionGap(before next: SearchSection) -> CGFloat {
    next.title != nil ? kSearchSectionTopSpace : kSearchRowSpacing
}

/// 列表滚动区的坐标空间名：吸顶裁剪和滚动偏移都在这里量。
private let kSearchScrollSpace = "tabSearchScroll"

/// 列表区高度上限：满 10 行。
private let kSearchListMaxHeight: CGFloat =
    CGFloat(kSearchVisibleRows) * kSearchRowHeight
    + CGFloat(kSearchVisibleRows - 1) * kSearchRowSpacing
    + kSearchListInset * 2

private func listHeight(content: CGFloat) -> CGFloat {
    min(content, kSearchListMaxHeight)
}

/// 底栏那条带子的高度：胶囊浮在列表底部上面（照 Raycast，用户 2026-09-27 要的：
/// Liquid Glass 胶囊 + 列表渐隐，不要横线、不要整条实底）。列表内容底部垫同样高，
/// 滚到底时最后一行停在胶囊上方。
private let kSearchFooterZone: CGFloat = 48
private let kSearchCapsuleHeight: CGFloat = 30
/// 列表顶部的渐隐高度，不超过列表内边距 —— 吸顶分组头的字从 5pt 左右开始，再宽就把字顶也淡掉了。
private let kSearchTopFade: CGFloat = 5

private func panelHeight(content: CGFloat) -> CGFloat {
    kSearchFieldHeight + listHeight(content: content) + kSearchFooterZone
}

// MARK: - 输入框

/// 让面板拿得到 SwiftUI 里那个 NSTextField（焦点、输入源都要在面板层做）。
@MainActor
final class SearchFieldHandle {
    weak var field: NSTextField?
    /// 输入法正在组字（field editor 有 marked text）。组字期间不能刷新列表、不能改
    /// 窗口高度 —— 那会把组字打断，上屏的就是拼音（用户 2026-09-26 反馈）。
    var isComposing: Bool {
        (field?.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
    }
    /// 用户改了输入且文字已经落定（组字中不算）。面板用它把攒着的尺寸变化补上、记一次「用户改了输入」。
    var onCommit: (() -> Void)?
}

/// 顶部输入框。用 NSTextField 而不是 SwiftUI TextField，为的是两件事：
/// 面板一弹出就能把它设成 first responder（不靠 FocusState 碰运气），
/// 以及 ↑↓ / 回车 / Esc 走 `doCommandBy` —— 中文输入法组字期间这些键归输入法，
/// 系统不会调到这里，天然不会打断组字。
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let handle: SearchFieldHandle
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void
    /// Tab = +1，⇧Tab = -1。
    let onTab: (Int) -> Void
    /// 输入框已经空了还按 ⌫。返回 true 表示接住了（二级退回一级）。
    let onDeleteWhenEmpty: () -> Bool

    func makeNSView(context: Context) -> NSTextField {
        // **必须是 NSSearchField，不能是 NSTextField**（2026-09-26 二分出来的）：
        // 普通文本框一建出来，SafariPlatformSupport 就会在本进程里挂一个自动填充
        // 卡片窗口（`SPRoundedWindow`，312×237 的 `NSRemoteView`），正常隐藏，但偶尔
        // 会上屏一帧 —— 就是用户反复报的「输入框下面闪一下小卡片」。关焦点、关掉
        // 全部自动功能、指定 contentType 都压不住；系统对搜索框不挂 AutoFill。
        // 搜索框自带的放大镜 / 取消钮 / 圆角底全部剥掉，外观由 SwiftUI 这边画。
        let field = NSSearchField()
        if let cell = field.cell as? NSSearchFieldCell {
            cell.searchButtonCell = nil
            cell.cancelButtonCell = nil
        }
        field.isBezeled = false
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: NSFont.systemFont(ofSize: 20),
                         .foregroundColor: NSColor.secondaryLabelColor])
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        handle.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        // 组字期间文本框里是「你好nih」、模型里是「你好」，这时候任何一次刷新（历史
        // 记录的回包到了、图标到了）都会走到这里；把模型的值写回去等于把组字掐断，
        // 上屏的就是拼音（用户 2026-09-26 报的「打字瞬间输入法出问题」）。
        // 模型只在打开面板时主动清空，其余时候文本框才是事实源。
        if !handle.isComposing, field.stringValue != text { field.stringValue = text }
        if field.placeholderAttributedString?.string != placeholder {
            field.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [.font: NSFont.systemFont(ofSize: 20),
                             .foregroundColor: NSColor.secondaryLabelColor])
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let parent: SearchField
        init(_ parent: SearchField) { self.parent = parent }
        /// 这一下 ⌫ 刚把二级退回一级：还按着不放的话，后面自动连发的 ⌫ 全部吞掉，
        /// 不然会接着删一级恢复出来的输入。松开再按（不是连发）就清掉。
        private var swallowDeleteRepeats = false

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            // 组字中的临时文字不算输入：不刷新列表，等上屏了再一起来
            guard !parent.handle.isComposing else { return }
            parent.text = field.stringValue
            parent.handle.onCommit?()
        }

        func control(_ control: NSControl, textView: NSTextView,
                     doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)):        parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)):          parent.onMove(-1)
            case #selector(NSResponder.insertNewline(_:)):   parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            case #selector(NSResponder.insertTab(_:)):       parent.onTab(1)
            case #selector(NSResponder.insertBacktab(_:)):   parent.onTab(-1)
            case #selector(NSResponder.deleteBackward(_:)):  return deleteBackward(in: textView)
            default: return false
            }
            return true
        }

        /// 空了再按 ⌫ = 退回上一级（照 Raycast，用户 2026-09-28 要的）。只认「重新按下」的那一下：
        /// 按住 ⌫ 删过滤词时，删空之后还在自动连发，那几下要是也算，就会一路退回一级、
        /// 再接着把一级恢复出来的输入删掉。组字期间 ⌫ 归输入法，走不到这里。
        private func deleteBackward(in textView: NSTextView) -> Bool {
            let isRepeat = NSApp.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false
            if !isRepeat { swallowDeleteRepeats = false }
            if isRepeat, swallowDeleteRepeats { return true }
            guard textView.string.isEmpty, !textView.hasMarkedText() else { return false }
            if isRepeat { return true }
            guard parent.onDeleteWhenEmpty() else { return false }
            swallowDeleteRepeats = true
            return true
        }
    }
}

// MARK: - SwiftUI 内容

private struct TabSearchView: View {
    @ObservedObject var model: TabSearchModel
    let fieldHandle: SearchFieldHandle
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var scheme
    /// 找到列表底下那个 NSScrollView 的探针（键盘滚动定位用）。
    @State private var scroll = SearchScrollState()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: kSearchIconGap) {
                // 在 ⌘↩ 的二级里换成「‹」：一眼看出在第几层，点它返回（点击由面板的鼠标监视器
                // 处理 —— 这一格同时是拖面板的把手，见 TabSearchPanel.isDragHandle）
                Image(systemName: model.inSubList ? "chevron.left" : "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: kSearchRowIconSize)
                SearchField(text: $model.query,
                            placeholder: placeholder,
                            handle: fieldHandle,
                            onMove: { model.move($0) },
                            onSubmit: { model.submit() },
                            onCancel: { if !model.escape() { onCancel() } },
                            onTab: { model.tabPressed($0) },
                            onDeleteWhenEmpty: {
                                // 只有二级（操作、进程列表）才有「上一级」；一级里空着按 ⌫ 什么都不做
                                guard model.inSubList else { return false }
                                return model.escape()
                            })
                    .frame(maxWidth: .infinity)

                modeIndicator
            }
            .padding(.horizontal, kSearchListInset + kSearchRowInset)
            .frame(height: kSearchFieldHeight)

            // 输入框下面不画线（用户 2026-09-28 定的，和底栏一样不用发丝线）：分区靠 54pt 的
            // 输入栏和列表内边距，滚上去的行在顶部 `kSearchTopFade` 里渐隐，不会被硬切

            // 列表一直铺到面板底，底栏胶囊浮在它上面；列表在底部那条带子里渐隐
            //（照 Raycast：不画横线、不铺整条实底）
            ZStack(alignment: .bottom) {
                Group {
                    if model.rows.isEmpty {
                        Text(emptyText)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: listHeight(content: model.contentHeight))
                            .frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        list
                    }
                }
                .frame(height: listHeight(content: model.contentHeight) + kSearchFooterZone)
                .mask(footerFade)

                footer
            }
        }
        .frame(width: kSearchPanelWidth)
        // 玻璃和内容之间垫一层色。玻璃的明暗由背后的网页决定（`tintColor` 只偏色相、
        // 不改明度，PasteMemo 那轮屏上量过），深色外观浮在白底网页上就是一块浑浊的
        // 中灰（用户 2026-09-26 截图）。深色压黑、浅色提白，保留一点透感即可 ——
        // 判据是「它可能出现在哪些背景上」：浏览器里多数是白底页。
        .background(scheme == .dark ? Color.black.opacity(0.42) : Color.white.opacity(0.35))
        // 窗口是 titled（见 present 里的说明），隐藏了的标题栏仍算安全区，
        // 不忽略的话输入框上方会空出一条标题栏高度
        .ignoresSafeArea()
    }

    private func rowView(_ row: SearchRow, index: Int) -> some View {
        SearchRowView(
            row: row,
            icon: model.icons[row.favIconUrl],
            selected: index == model.cursor,
            isCurrent: row.id == model.currentID,
            quickKey: model.commandHeld && index < kSearchQuickPickCount ? index + 1 : nil,
            closable: model.showsCloseButtons,
            browserBadge: model.drawsBrowserBadges ? model.badgeProvider?(row).browser : nil,
            profileBadge: model.showBrowserBadges ? model.badgeProvider?(row).profile : nil,
            searchBrowser: model.searchBrowser,
            defaultOpener: model.openers.first,
            defaultOpenerIcon: model.openers.first.flatMap { model.icons["file:" + $0.path] },
            compact: model.actionTarget != nil,
            duplicates: { if case .tab(let item) = row { return model.duplicateCount(of: item) } else { return 1 } }(),
            mixed: model.inMixedSection(index),
            leftAgo: relativeTime(msEpoch: model.recentLeftAt[row.id]),
            appRunning: { if case .app(let app) = row { return model.isRunning(app) } else { return false } }(),
            showsVersion: model.optionHeld,
            armed: model.armedID == row.id,
            processExited: model.exitedProcesses.contains(row.id),
            processEnding: model.endingProcesses.contains(row.id),
            onHover: { model.setCursor(index, source: .mouse) },
            onPick: { model.onPick?(row) },
            onClose: { model.onCloseTab?(row.id) },
            onSecondaryClick: {
                // 右键 = 选中这一行再 ⌘↩（用户 2026-09-29 要的）；已经在操作列表里就不管
                guard model.actionTarget == nil else { return }
                model.setCursor(index, source: .mouse)
                model.showActions()
            },
            onPointer: { inside in
                if inside { model.pointerIndex = index } else if model.pointerIndex == index { model.pointerIndex = nil }
            })
    }

    private var list: some View {
        ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
            let sections = model.sections
            // 「全部」里分组头吸顶（用户 2026-09-27 要的）。其他模式只有一段、没有头。
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { position, section in
                    Section {
                        ForEach(Array(model.rows[section.range].enumerated()), id: \.element.id) { offset, row in
                            rowView(row, index: section.range.lowerBound + offset)
                                .modifier(PinnedHeaderClip(active: section.title != nil))
                                .padding(.top, offset == 0 ? 0 : kSearchRowSpacing)
                                .id(row.id)
                        }
                        if position + 1 < sections.count {
                            Color.clear.frame(height: searchSectionGap(before: sections[position + 1]))
                        }
                    } header: {
                        if section.title != nil { sectionHeader(section) }
                    }
                }
            }
            .padding(kSearchListInset)
            // 底栏胶囊那条带子：内容垫同样高，滚到底时最后一行停在胶囊上方
            .padding(.bottom, kSearchFooterZone)
            .background(ScrollViewProbe(state: scroll).id(kSearchListTopAnchor))
        }
        .coordinateSpace(name: kSearchScrollSpace)
        // 输入变了（包括 Esc 清空）列表回到顶：最相关的在最上面，鼠标滚下去之后接着打字
        // 的话游标落在第一行、视野却停在下面
        .onChange(of: model.query) { _, _ in
            guard let scrollView = scroll.probe?.enclosingScrollView else { return }
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        // 用户自己改了输入：回到顶要走 SwiftUI 自己的 scrollTo（2026-09-29 用户报的：滚下去再打字，列表
        // 停在新结果的底部）。上面直接设 clip 偏移的那一下在新内容排版之前，SwiftUI 排版时会按它自己记的
        // 滚动位置（鼠标 / 触控板滚过的那个）摆回去；scrollTo 改的是它自己那份，排版之后执行，不会被盖回去。
        // 只在用户改输入时用：它是延后执行的，进出操作列表时会把随后「滚到原来那一行」的 reveal 盖掉。
        .onChange(of: model.userEdits) { _, _ in
            proxy.scrollTo(kSearchListTopAnchor, anchor: .top)
        }
        .onChange(of: model.cursor) { _, cursor in
            guard model.cursorSource == .keyboard,
                  model.rows.indices.contains(cursor) else { return }
            reveal(cursor)
        }
        }
    }

    /// 列表在底栏那条带子里渐隐：上沿全显、到面板底边全透明。滚过去的行淡进玻璃里，
    /// 胶囊浮在上面不压一条实底。
    private var footerFade: some View {
        VStack(spacing: 0) {
            // 顶部一道窄渐隐：没滚动时这段正好是列表内边距（空的），看不出来；滚动时行淡进输入栏
            LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: kSearchTopFade)
            Rectangle()
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: kSearchFooterZone)
        }
    }

    /// 键盘移动游标后把那一行滚进视野。吸顶的分组头盖着视口最上面一条，往上滚时行要停在
    /// 分组头下面：`scrollTo(anchor: nil)` 会把行贴着视口顶放，正好被头压住。
    ///
    /// 偏移直接读、直接设底层的 NSScrollView，目标位置按版面（`placement`）算。**别换回
    /// GeometryReader + preference 读偏移**：macOS 上 ScrollView 滚动时，内容整块的 frame
    /// 在滚动坐标系里不更新（2026-09-27 独立 demo 实测：真实偏移 155 / 300，读到的一直是 0），
    /// 于是「往上走到视口外」永远判成「看得见」、不滚 —— 用户报的「方向键走着走着选中项看不见了」。
    /// 行、分组头各自的 frame 是会更新的，`PinnedHeaderClip` 不受影响。
    private func reveal(_ index: Int) {
        guard let place = model.placement(of: index),
              let scrollView = scroll.probe?.enclosingScrollView,
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let offset = clip.bounds.minY          // 文档视图是翻转的：y 就是离顶的距离
        // 底栏那条带子里的行是渐隐、被胶囊压着的，不算看得见
        let viewport = clip.bounds.height - kSearchFooterZone
        let rowHeight = model.rowHeight(at: index)
        let cover = place.titled ? kSearchStickyHeaderHeight : 0
        // 最后一行连底部内边距一起露出来
        let bottom = place.top + rowHeight + (index == model.rows.count - 1 ? kSearchListInset : 0)
        let target: CGFloat
        if place.top < offset + cover {
            // 段里第一行：减掉头的高度正好是头顶，头和行一起露出来；
            // 离顶只剩列表内边距那点距离时直接回到顶，别把内边距藏掉
            target = place.top - cover <= kSearchListInset ? 0 : place.top - cover
        } else if bottom > offset + viewport {
            target = bottom - viewport
        } else {
            return
        }
        let clamped = min(max(0, target), max(0, document.frame.height - clip.bounds.height))
        guard clamped != offset else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clamped))
        scrollView.reflectScrolledClipView(clip)
    }

    /// 输入框右侧的当前模式：模式名 + ⇥ 提示，点一下切到下一个（用户不要单独一行胶囊）。
    private var modeIndicator: some View {
        HStack(spacing: 6) {
            // 插件在联网取数据（搜索、进列表）：转圈，免得看起来卡住
            if model.pluginBusy, model.pluginListID != nil {
                ProgressView().controlSize(.small)
            }
            // 胶囊，和底栏同一种形状语言
            // 进程列表里是排序（CPU / 内存），Tab 或点一下换
            // 插件列表里写插件名，不带 ⇥（这一层 Tab 不做事）
            // 最近文件同插件列表：写它自己的名字，不带 ⇥
            let inPlugin = (model.pluginListID != nil || model.inRecentFiles) && model.actionTarget == nil
            Text(model.inRecentFiles && model.actionTarget == nil ? RecentFilesCommand.name
                 : inPlugin ? (model.pluginListTitle ?? "")
                 : model.inProcesses && model.actionTarget == nil ? model.processSort.label : model.mode.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.75))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08)))
            if !inPlugin { Keycap(label: "⇥") }
        }
        .fixedSize()
        .contentShape(Rectangle())
        .onTapGesture { model.cycleMode(1) }
        .help(model.inProcesses && model.actionTarget == nil
              ? L10n.t("Tab 切换排序：\(ProcessSort.allCases.map(\.label).joined(separator: " → "))",
                       "Tab changes sort: \(ProcessSort.allCases.map(\.label).joined(separator: " → "))")
              : L10n.t("Tab 切换：\(model.modes.map(\.label).joined(separator: " → "))",
                       "Tab cycles: \(model.modes.map(\.label).joined(separator: " → "))"))
    }

    /// 输入框占位跟着模式走（用户点名：写死「搜索标签」和列表对不上）。
    private var placeholder: String {
        if let target = model.actionTarget {
            let name = target.displayTitle
            let short = name.count > 30 ? String(name.prefix(29)) + "…" : name
            if case .selection = target { return L10n.t("「\(short)」的打开方式", "Open “\(short)” with…") }
            return L10n.t("「\(short)」的操作", "Actions for “\(short)”")
        }
        if model.inProcesses { return L10n.t("按名称、端口或 PID 过滤", "Filter by name, port or PID") }
        if model.inRecentFiles { return L10n.t("按文件名或位置过滤", "Filter by file name or location") }
        if let id = model.pluginListID, let plugin = model.plugins.plugin(id) {
            if let scope = model.pluginScope { return scope.placeholder ?? L10n.t("搜索\(scope.title)", "Search \(scope.title)") }
            return plugin.listPlaceholder ?? L10n.t("搜索\(plugin.title)", "Search \(plugin.title)")
        }
        switch model.mode {
        case .all:       return L10n.t("搜索全部", "Search everything")
        case .tabs:      return L10n.t("搜索浏览器标签", "Search browser tabs")
        case .actions:   return L10n.t("搜索互联网内容", "Search the web")
        case .history:   return L10n.t("搜索历史记录", "Search history")
        case .bookmarks: return L10n.t("搜索浏览器书签", "Search browser bookmarks")
        case .closed:    return L10n.t("搜索最近关闭的标签", "Search recently closed tabs")
        case .folders:   return L10n.t("搜索收藏的文件夹", "Search favorite folders")
        case .apps:      return L10n.t("搜索应用", "Search apps")
        }
    }

    /// 列表空着时那句话，按模式说清「为什么空」。
    private var emptyText: String {
        let noQuery = model.query.trimmingCharacters(in: .whitespaces).isEmpty
        if case .selection = model.actionTarget {
            return noQuery ? L10n.t("没有能打开它的应用", "No app can open it")
                           : L10n.t("没有匹配的应用", "No matching apps")
        }
        if model.actionTarget != nil { return L10n.t("没有匹配的操作", "No matching actions") }
        if model.inProcesses {
            if !model.processesLoaded { return L10n.t("正在读取进程", "Loading processes") }
            return noQuery ? L10n.t("没有可以结束的进程", "No processes to kill") : L10n.t("没有匹配的进程", "No matching processes")
        }
        if model.inRecentFiles {
            if !model.recentFilesLoaded { return L10n.t("正在读取…", "Loading…") }
            if model.recentFilesFailed { return L10n.t("读不到 Spotlight 的记录", "Couldn't read from Spotlight") }
            return noQuery ? L10n.t("30 天内没有打开过的文件", "No files opened in the last 30 days")
                           : L10n.t("没有匹配的文件", "No matching files")
        }
        if let id = model.pluginListID {
            if !model.pluginLoaded { return L10n.t("正在读取…", "Loading…") }
            if model.pluginFailed { return L10n.t("取不到数据，过一会儿再试。", "Couldn't load. Try again in a moment.") }
            let empty = model.pluginScope != nil ? model.pluginScope?.empty : model.plugins.plugin(id)?.listEmptyText
            return noQuery ? (empty ?? L10n.t("还没有内容", "Nothing here yet"))
                           : L10n.t("没有匹配的结果", "No results")
        }
        switch model.mode {
        case .all, .tabs: return model.all.isEmpty ? L10n.t("还没有浏览器标签", "No browser tabs yet") : L10n.t("没有匹配的浏览器标签", "No matching browser tabs")
        case .actions:   return L10n.t("输入要搜的内容", "Type something to search for")
        case .history:   return noQuery ? L10n.t("还没有历史记录", "No history yet") : L10n.t("没有匹配的历史记录", "No matching history")
        case .bookmarks: return noQuery ? L10n.t("还没有浏览器书签", "No browser bookmarks yet") : L10n.t("没有匹配的浏览器书签", "No matching browser bookmarks")
        case .closed:    return noQuery ? L10n.t("还没有关闭过标签", "Nothing closed yet") : L10n.t("没有匹配的已关闭标签", "No matching closed tabs")
        case .folders:   return model.folders.isEmpty ? L10n.t("还没有收藏文件夹。状态栏菜单里可以添加。", "No favorite folders yet. Add one from the menu bar.") : L10n.t("没有匹配的文件夹", "No matching folders")
        case .apps:      return model.apps.isEmpty ? L10n.t("正在读取应用列表", "Loading apps") : L10n.t("没有匹配的应用", "No matching apps")
        }
    }

    /// 底栏（照 Raycast 的 Liquid Glass 胶囊，浮在列表渐隐的底部上）：右边胶囊写
    /// 「回车做什么 ↵ ｜ 操作 ⌘↩」；展开操作后左边多一个胶囊写在对谁操作（带它自己的图标：
    /// App 是 App 图标、网页是站点图标，用户点名），右边变成「执行 ↵ ｜ 返回 esc」。每一项都能点。
    /// 胶囊的左右边和选中底的左右边对齐（都缩进 `kSearchListInset`）。
    private var footer: some View {
        HStack(spacing: 8) {
            if model.actionTarget == nil, model.extensionOutdated {
                // 扩展要更新：不打断，只在底栏左边挂一个（用户 2026-09-27 要的），点了看升级说明。
                // 图标、文字落在列表的图标列、文字列上（同下面的对象胶囊）
                HStack(spacing: kSearchIconGap) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                        .frame(width: kSearchRowIconSize)
                    Text(L10n.t("扩展需要更新", "Extension update required"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.9))
                }
                .modifier(GlassCapsule(leading: kSearchRowInset))
                .fixedSize()
                .contentShape(Capsule())
                .onTapGesture { model.onExtensionUpdateTap?() }
                .help(L10n.t("下载最新的扩展包替换原文件夹，再到 chrome://extensions 重新加载。",
                             "Download the latest extension zip, replace the folder, then reload it in chrome://extensions."))
            }
            if let target = model.actionTarget {
                // 图标、文字正好落在上面列表的图标列、文字列上（用户 2026-09-28 量出来错开了：
                // 前面那个「‹」把两样都往右顶了一截）。「‹」去掉 —— 右边胶囊有「返回 esc」，
                // 点这个胶囊本身也返回。胶囊和选中底同样缩进 kSearchListInset，里面左边距用
                // 行的 kSearchRowInset，图标格子同宽，所以列就对上了。
                HStack(spacing: kSearchIconGap) {
                    SearchRowIcon(row: target, icon: model.icons[target.favIconUrl],
                                  searchBrowser: model.searchBrowser, box: kSearchRowIconSize, compact: true)
                    Text(target.displayTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .modifier(GlassCapsule(leading: kSearchRowInset))
                .contentShape(Capsule())
                .onTapGesture { _ = model.escape() }
                .layoutPriority(-1)
            } else if let id = model.pluginListID, let plugin = model.plugins.plugin(id) {
                // 插件列表：左边写在哪个插件里（同进程列表），点它返回
                HStack(spacing: kSearchIconGap) {
                    PluginIconTile(icon: plugin.icon, symbol: plugin.symbol, tint: plugin.tint, side: 17)
                        .frame(width: kSearchRowIconSize)
                    // 进了几层就写一条路径：开发工具箱 › JWT 解码
                    Text(([plugin.title] + model.pluginScopes.map(\.title)).joined(separator: " › "))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .modifier(GlassCapsule(leading: kSearchRowInset))
                .contentShape(Capsule())
                .onTapGesture { _ = model.escape() }
                .layoutPriority(-1)
                if let version = model.pluginUpdates[id] {
                    pluginUpdateButton(id: id, version: version)
                }
            } else if model.inRecentFiles {
                // 最近文件：左边写在哪一层（同进程列表），点它返回
                HStack(spacing: kSearchIconGap) {
                    PluginIconTile(icon: BuiltinPluginIcons.recentFiles, symbol: RecentFilesCommand.symbol,
                                   tint: RecentFilesCommand.tint, side: 17)
                        .frame(width: kSearchRowIconSize)
                    Text(RecentFilesCommand.name)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                }
                .modifier(GlassCapsule(leading: kSearchRowInset))
                .contentShape(Capsule())
                .onTapGesture { _ = model.escape() }
                .layoutPriority(-1)
            } else if model.inProcesses {
                // 进程列表：左边写在哪一层（同操作列表的对象胶囊），点它返回
                HStack(spacing: kSearchIconGap) {
                    PluginIconTile(icon: BuiltinPluginIcons.processes, symbol: ProcessesCommand.symbol,
                                   tint: ProcessesCommand.tint, side: 17)
                        .frame(width: kSearchRowIconSize)
                    Text(ProcessesCommand.title)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                }
                .modifier(GlassCapsule(leading: kSearchRowInset))
                .contentShape(Capsule())
                .onTapGesture { _ = model.escape() }
                .layoutPriority(-1)
            }
            Spacer(minLength: 8)
            if model.selectedRow != nil || model.actionTarget != nil {
                HStack(spacing: 10) {
                    if let row = model.selectedRow {
                        footerAction(model.armedID == row.id ? L10n.t("确认", "Confirm") : row.enterTitle(defaultOpener: model.openers.first),
                                     keys: ["↩"], primary: true) {
                            model.onPick?(row)
                        }
                    }
                    if model.actionTarget != nil {
                        if model.selectedRow != nil { footerSeparator }
                        footerAction(L10n.t("返回", "Back"), keys: ["esc"]) { _ = model.escape() }
                    } else if let row = model.selectedRow, model.hasActions(row) {
                        footerSeparator
                        footerAction(L10n.t("操作", "Actions"), keys: ["⌘", "↩"]) { model.showActions() }
                    }
                }
                .modifier(GlassCapsule())
                .fixedSize()
            }
        }
        .padding(.horizontal, kSearchListInset)
        .frame(height: kSearchFooterZone)
    }

    /// 插件有新版本：插件名胶囊旁边一个「更新到 x」，点了就地更新（同设置 → 插件里的那个按钮，同一个词条），
    /// 装好了列表按新版本重新取一次（`pluginDidUpdate`）。更新中图标换成转圈、字压淡，再点不做事。
    private func pluginUpdateButton(id: String, version: String) -> some View {
        let updating = model.updatingPlugins.contains(id)
        return HStack(spacing: 6) {
            if updating {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)
            }
            Text(L10n.t("更新到 \(version)", "Update to \(version)"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(updating ? 0.5 : 0.9))
                .lineLimit(1)
        }
        .modifier(GlassCapsule())
        .fixedSize()
        .contentShape(Capsule())
        .onTapGesture {
            guard !updating else { return }
            model.onPluginUpdate?(id)
        }
    }

    private var footerSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.18))
            .frame(width: 1, height: 14)
    }

    private func footerAction(_ title: String, keys: [String], primary: Bool = false,
                              action: @escaping () -> Void) -> some View {
        // 胶囊里的字和键帽统一亮色（用户 2026-09-27 点名：「操作」不要专门压灰），
        // 主次只靠字重分
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: primary ? .semibold : .medium))
                .foregroundStyle(Color.primary.opacity(0.9))
                .lineLimit(1)
            HStack(spacing: 3) {
                ForEach(keys, id: \.self) { Keycap(label: $0, bright: true) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    /// 分组头：一行小字，和下面行的标题左对齐，没有分隔线（Raycast 的样子）。
    /// 吸顶时不垫底色（垫了就是玻璃上横着一条色带），滚上去的行由 `PinnedHeaderClip` 在它下沿裁掉。
    /// 头自己接住 hover：吸顶时底下压着被裁掉的行，不接的话鼠标停在头上会选中一行看不见的。
    /// 截断的段右边写「还有 N 条」（历史写「更多」），能跳时后面跟 ⇥、点一下也跳。
    private func sectionHeader(_ section: SearchSection) -> some View {
        HStack(spacing: 0) {
            Text(section.title ?? "")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.5))
                .padding(.leading, kSearchRowIconSize + kSearchIconGap)
            Spacer(minLength: 8)
            if section.hidden > 0 || section.moreUnknown {
                HStack(spacing: 5) {
                    Text(section.moreUnknown ? L10n.t("更多", "More")
                                             : L10n.t("还有 \(section.hidden) 条", "\(section.hidden) more"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.primary.opacity(0.4))
                    if section.jump != nil { Keycap(label: "⇥", small: true) }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let jump = section.jump { model.select(jump) }
                }
            }
        }
        .frame(height: kSearchSectionHeaderHeight)
        .padding(.bottom, kSearchSectionRuleSpace)
        .padding(.horizontal, kSearchRowInset)
        .contentShape(Rectangle())
        .onHover { _ in }
    }
}

/// 列表内容里埋的一个空 NSView，经它的 `enclosingScrollView` 拿到 SwiftUI ScrollView
/// 底下真正的 NSScrollView。引用类型，存进去不触发重绘。
private final class SearchScrollState {
    weak var probe: NSView?
}

/// 列表内容最顶上的锚点（挂在铺满内容的 ScrollViewProbe 上，不占版面）：`scrollTo` 回到顶用。
private let kSearchListTopAnchor = "search-list-top"

private struct ScrollViewProbe: NSViewRepresentable {
    let state: SearchScrollState

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        state.probe = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { state.probe = view }
}

/// 有吸顶分组头的段里的行：滚进视口最上面那条带子（分组头钉着的位置）的部分裁掉。
/// 分组头不垫底色，不裁的话滚上去的行和头上的字叠在一起。行只有在头吸顶时才会进这条带子
/// （没吸顶时行总在自己的头下面），所以不用判断头吸没吸顶。
private struct PinnedHeaderClip: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.mask {
                GeometryReader { geo in
                    let top = geo.frame(in: .named(kSearchScrollSpace)).minY
                    Rectangle().padding(.top, min(geo.size.height, max(0, kSearchStickyHeaderHeight - top)))
                }
            }
        } else {
            content
        }
    }
}

/// 行首图标（主列表、操作列表、底栏左边的胶囊共用一份）。`box` 是格子边长 —— 格子宽度
/// 不随图标种类变，文字列才能在全面板落在同一条竖线上。
private struct SearchRowIcon: View {
    let row: SearchRow
    let icon: IconInfo?
    var searchBrowser: String? = nil
    var box: CGFloat = kSearchRowIconSize
    /// 紧凑（操作列表 / 底栏）：App 图标不放大、符号小一号。
    var compact = false
    /// 非 nil 时右下角叠这个浏览器的图标：网页类的行认得出是哪个浏览器的，和 App 行分得开。
    var browserBadge: String? = nil

    var body: some View {
        content.frame(width: box, height: box)
            .overlay(alignment: .bottomTrailing) { badge }
    }

    /// 浏览器图标自带一圈透明边距，13pt 画出来实际约 10pt；往格子外探出 4pt，
    /// 和放大到 28pt 画的 App 图标占地差不多。玻璃底色随背后变，垫不了同色描边隔开，用一点阴影。
    @ViewBuilder
    private var badge: some View {
        if let browserBadge, let image = BrowserSupport.icon(browserBadge) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: kSearchBrowserBadgeSize, height: kSearchBrowserBadgeSize)
                .shadow(color: .black.opacity(0.30), radius: 1, y: 0.5)
                .offset(x: 4, y: 4)
                .help(BrowserSupport.displayName(browserBadge))
        }
    }

    /// App 图标自带一圈透明边距，按 favicon 的格子画会显小：两行的行里放大到 28/22 画，
    /// 格子不变、文字不动；紧凑行里行高只有 34，放大就顶到上下边了，按格子画。
    private var appSide: CGFloat { compact ? imageSide * 1.15 : box * 28 / 22 }
    private var symbolSize: CGFloat { box * (compact ? 0.62 : 0.68) }
    /// 操作方块的边长：和同一种行里 App 图标看上去的大小一样（App 图标自带透明边距，
    /// 紧凑行画 18.4 实际约 17，两行的行画 28 实际约 22）。
    private var tileSide: CGFloat { compact ? 17 : 22 }
    /// 站点图标画多大。紧凑行里别撑满格子：旁边几行是 14pt 的线性符号，满格的彩色图标
    /// 显大一圈（用户 2026-09-27 截图）；缩到 16，格子宽度不变、文字不动。
    private var imageSide: CGFloat { compact ? min(box, 16) : box }

    @ViewBuilder
    private var content: some View {
        switch row {
        case .pluginItem(let r):
            if let pluginIcon = r.pluginIcon {
                // 插件自己的图标（Claude Code 的会话行）：同插件入口命令那一块，别的插件图标也是这么画
                PluginIconTile(icon: pluginIcon, symbol: "puzzlepiece.fill", tint: .gray, side: tileSide)
            } else if r.appPath != nil, let icon {
                Image(nsImage: icon.image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: appSide, height: appSide)
            } else {
                PluginTextTile(text: r.iconText ?? String(r.title.prefix(1)), tint: PluginTint.color(r.iconTint ?? "gray"),
                               side: tileSide)
            }
        case .pluginAction(let action, _):
            ActionTile(symbol: action.symbol ?? "circle.fill", tint: action.destructive ? .red : .gray, side: tileSide)
        case .command(let command, let target):
            if command == .primary {
                // 默认动作用对象自己的图标：动作和对象在视觉上连在一起（Raycast 的做法）
                SearchRowIcon(row: target, icon: icon, searchBrowser: searchBrowser, box: box, compact: compact)
            } else {
                ActionTile(symbol: command.symbol(for: target), tint: command.tint, side: tileSide)
            }
        case .bookmark, .history:
            // 图标由 helper 按域名向扩展要（Chrome 缓存的），还没到就先用类型图标占位
            if let icon {
                Image(nsImage: icon.image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: imageSide, height: imageSide)
            } else {
                Image(systemName: { if case .bookmark = row { return "bookmark" } else { return "clock" } }())
                    .font(.system(size: symbolSize, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        case .appCommand(let command, nil):
            // 系统命令没有 App 图标：方块里画它自己的符号，和旁边的 App 图标一个形状。
            // 代表整个插件的命令（结束进程…、插件列表入口）画插件的图标；其余的底色是所属插件的颜色
            // （`PluginRegistry.commands` 补的），都和设置里那个插件图标对得上；不归插件的留灰
            if let icon = command.icon {
                PluginIconTile(icon: icon, symbol: command.symbol, tint: command.tint ?? .gray, side: tileSide)
            } else if let tint = command.tint {
                PluginSymbolTile(symbol: command.symbol, tint: tint, side: tileSide)
            } else {
                ActionTile(symbol: command.symbol, tint: .gray, side: tileSide)
            }
        case .folder, .opener, .openWith, .selection, .selectionOpener, .app, .appCommand, .window, .process, .calculation, .file, .path:
            // 本机文件 / App 的图标由 iconProvider 同步取（`file:` 键）；命令画它那个 App 的图标，
            // 计算结果画「计算器」的
            if let icon {
                let isApp: Bool = {
                    switch row {
                    case .folder, .selection, .file, .path: return false
                    default: return true
                    }
                }()
                Image(nsImage: icon.image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: isApp ? appSide : imageSide + 2, height: isApp ? appSide : imageSide + 2)
            } else {
                Image(systemName: {
                    switch row {
                    case .folder:    return "folder"
                    case .path(let f): return f.isDirectory ? "folder" : "doc"
                    case .selection, .file: return "doc"
                    case .process(let p) where !p.isApp: return "terminal"
                    case .calculation: return "plus.forwardslash.minus"
                    default:         return "app"
                    }
                }())
                    .font(.system(size: symbolSize, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        case .action(.webSearch):
            // 默认搜索引擎那行用要执行搜索的那个浏览器的 App 图标（用户点名）
            if let searchBrowser, let appIcon = BrowserSupport.icon(searchBrowser) {
                Image(nsImage: appIcon).resizable().interpolation(.high).scaledToFit()
                    .frame(width: appSide, height: appSide)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        case .action(let a):
            // 站内搜索用那个站的 favicon（和书签行同一条路取），没到之前用类型图标
            if let icon {
                Image(nsImage: icon.image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: imageSide, height: imageSide)
            } else {
                Image(systemName: a.symbol)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        case .tab, .closed, .url:
            // 网址直达画要打开的那个站的图标（和书签同一条路取；用户 2026-09-30 嫌原来的箭头方块丑）
            if let icon {
                Image(nsImage: icon.image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: imageSide, height: imageSide)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: symbolSize, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 键帽：底栏、⌘ 数字角标、⇥ 提示共用这一款（圆角方块 + 细描边），全面板只有一种按键长相。
private struct Keycap: View {
    let label: String
    var small = false
    /// 底栏胶囊里用亮色；列表里的角标、⇥ 仍是次级色，别和标题抢
    var bright = false

    var body: some View {
        // 18 / 15：20 的版本在胶囊里显得顶（用户 2026-09-27 要小一号）
        let side: CGFloat = small ? 15 : 18
        Text(label)
            .font(.system(size: small ? 9.5 : 10.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.primary.opacity(bright ? 0.9 : 0.65))
            .padding(.horizontal, label.count > 1 ? (small ? 4 : 5) : 0)
            .frame(minWidth: side, minHeight: side)
            .background(RoundedRectangle(cornerRadius: small ? 3.5 : 4.5, style: .continuous)
                .fill(Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: small ? 3.5 : 4.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5))
    }
}

/// 底栏的胶囊：macOS 26 起是系统的 Liquid Glass（`.glassEffect`，折射的是底下渐隐的列表），
/// 之前的系统退回磨砂材质 + 细描边。
private struct GlassCapsule: ViewModifier {
    /// 左边距。底栏左边那两个胶囊用行的内边距，让图标、文字和列表对齐。
    var leading: CGFloat = 12

    func body(content: Content) -> some View {
        let shaped = content
            .padding(.leading, leading)
            .padding(.trailing, 12)
            .frame(height: kSearchCapsuleHeight)
        if #available(macOS 26.0, *) {
            shaped.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            shaped
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        }
    }
}

/// 列表里的一行：favicon、标题、域名；行尾按住 ⌘ 时是 ⌘n 角标，hover 时（活标签）
/// 是 ✕（关标签的唯一入口，⌘⌫ 留给删输入），否则是「多久之前」（当前标签写「当前」，已关闭写「x 前关闭」）。
private struct SearchRowView: View {
    let row: SearchRow
    let icon: IconInfo?
    let selected: Bool
    let isCurrent: Bool
    let quickKey: Int?
    let closable: Bool
    /// 非 nil 时行首图标右下角叠这个浏览器的图标（跨浏览器搜索、多浏览器；「最近使用」里一律画）。
    let browserBadge: String?
    /// 跨浏览器搜索、同一个浏览器开了多个 Profile：行尾写是哪个 Profile 的（混排段里写在第二行）。
    var profileBadge: String? = nil
    /// 「搜索」操作行行首画的浏览器（搜索会发给它）。
    let searchBrowser: String?
    /// 文件夹行：回车默认用的打开方式及其图标。
    let defaultOpener: OpenerApp?
    let defaultOpenerIcon: IconInfo?
    /// 操作列表里的行：单行、矮一截，不画副标题。
    var compact = false
    /// 活标签：同网址的一共几个（>1 行尾标「重复」）。
    var duplicates = 1
    /// 在混排段里（最近使用、推荐、最佳匹配）：副标题开头写分类名（标签写浏览器名）。
    var mixed = false
    /// 标签、App、窗口行尾写的「x 前」：离开它多久了（不是切到它多久了，用户 2026-09-29 定的口径，
    /// 2026-11-23 起所有表都这么写）。
    var leftAgo: String? = nil
    /// App 行：正在运行（模型缓存的结果，见 `TabSearchModel.runningApps`）。
    var appRunning = false
    /// ⌥ 按着：App 行副标题末尾接版本号（`TabSearchModel.optionHeld`）。
    var showsVersion = false
    /// 按了一次回车、等第二次确认（结束进程、退出 App）：字标红，行尾写「再按 ↩ 确认」。
    var armed = false
    /// 进程行：已经退出了（留在原位、压暗）/ 正在退出。
    var processExited = false
    var processEnding = false
    let onHover: () -> Void
    let onPick: () -> Void
    let onClose: () -> Void
    /// 右键（或按住 ⌃ 点）：进这一行的操作（二级）。
    var onSecondaryClick: () -> Void = {}
    /// 鼠标进 / 出这一行（给面板的右键拦截认「点的是哪一行」）。
    var onPointer: (Bool) -> Void = { _ in }

    /// 这次点击是右键或按住 ⌃ 点（看 `currentEvent`）。**只是兜底**：测试程序里这样能分出右键，
    /// 真实面板里却不管用（列表在 ScrollView 里，原因没抓到），右键的正路是面板层的鼠标监视器。
    /// 盖一层只接右键的 NSView 也试过，右键到不了它。
    private static var isSecondaryClick: Bool {
        guard let event = NSApp.currentEvent else { return false }
        return event.type == .rightMouseDown || event.type == .rightMouseUp
            || event.modifierFlags.contains(.control)
    }

    @Environment(\.colorScheme) private var scheme
    @State private var lastMouseScreenPoint: CGPoint?
    @State private var hovering = false

    private var title: String { row.displayTitle }

    /// 删除类操作、等确认的那一行：图标和字标红。
    private var destructive: Bool {
        if armed { return true }
        if case .command(let command, _) = row { return command.isDestructive }
        if case .pluginAction(let action, _) = row { return action.destructive }
        return false
    }

    /// 副标题写它在哪、属于谁（统一写法，用户 2026-11-23 定的）。分在哪一类由分组头说；混排段（`mixed`）
    /// 没有这样的分组头，开头加分类名（「最近关闭 · github.com」）。「运行中」不在这里，由 `showsRunning`
    /// 接在末尾、带一个绿点。书签是「书签文件夹 · 完整地址」（用户要看到地址；放不下末尾省略），根下的只有地址。
    /// 按住 ⌥ 时 App 在这些后面再接版本号（「/Applications · 1.19.1」「1.19.1 · 运行中 ●」）。
    private var subtitle: String {
        func kind(_ name: String, _ rest: String) -> String {
            guard mixed else { return rest }
            return rest.isEmpty ? name : name + " · " + rest
        }
        switch row {
        // 标签在混排段里开头写浏览器名（「Chrome · 域名」，多 Profile 时「Chrome · 工作 · 域名」）：
        // 和「应用 · 运行中」对称，浏览器名就说明了它是网页
        case .tab(let item):
            let host = Self.host(of: item.tab.url)
            guard mixed else { return host }
            return [browserBadge.map(BrowserSupport.displayName), profileBadge, host.isEmpty ? nil : host]
                .compactMap { $0 }.joined(separator: " · ")
        case .closed(let entry): return kind(L10n.t("最近关闭", "Recently closed"), Self.host(of: entry.url))
        case .url(let url, _):   return url
        case .bookmark(let bm):  return kind(L10n.t("浏览器书签", "Browser bookmark"), bm.path.isEmpty ? bm.url : "\(bm.path) · \(bm.url)")
        case .history(let h):    return kind(L10n.t("历史记录", "History"), Self.host(of: h.url))
        case .action(let a):     return a.subtitle
        case .folder(let f):     return kind(L10n.t("文件夹", "Folder"), (f.path as NSString).abbreviatingWithTildeInPath)
        case .opener(_, let f):  return L10n.t("打开「\(f.name)」", "Open “\(f.name)”")
        case .app(let a):
            // 按住 ⌥ 时版本号垫在最后（「运行中 ●」之前，绿点总在行尾；用户 2026-11-24 要的：平时不占地方）。
            // 网页应用不写：它的 Info.plist 版本是浏览器生成的壳，不是网站的
            let version = showsVersion && a.webApp == nil ? a.version : nil
            // 混排段：「应用 · 注释」「网页应用 · 注释」，开头的词说明是什么（写网址的是标签）
            if mixed { return [Self.appKind(a), a.comment, version].compactMap { $0 }.joined(separator: " · ") }
            // 网页应用写「Chrome 网页应用 · v2ex.com」：所在目录（~/Applications/Chrome Apps.localized）说明不了它是什么。
            // 只靠这行字和普通 App 分开，不画浏览器角标：网站 logo + 角标就是标签行的长相（用户 2026-11-23 看过实物否掉的）
            if let web = a.webApp {
                let kind = web.browser.map { browser in
                    let name = BrowserSupport.displayName(browser)
                    return L10n.t("\(name) 网页应用", "\(name) Web App")
                } ?? L10n.t("网页应用", "Web App")
                let host = Self.host(of: web.url)
                return [a.comment, kind, host.isEmpty ? nil : host].compactMap { $0 }.joined(separator: " · ")
            }
            // 访达注释（搜注释命中时看得出是因为它）、运行中；两样都没有才写所在目录（运行中的 App 多半都在
            // /Applications，那行字等于没说，用户 2026-09-29 定的；但第二行也别空着）
            let place = a.comment ?? (appRunning ? nil : (a.path as NSString).deletingLastPathComponent)
            return [place, version].compactMap { $0 }.joined(separator: " · ")
        // 副标题写作用对象或主人：窗口命令写「Muxy 的窗口」，App 的命令写 App 名，系统级的写 macOS（品牌名不翻译；
        // 别用 L10n.t("系统", "System")，英文「System」已经是外观设置里「跟随系统」的词条，按英文查表会串成「跟隨系統」）。
        // 插件列表的入口（股票…）给的是空串：标题就是插件名，分组头又写着「插件」
        case .appCommand(let c, let a): return c.subtitle ?? a?.name ?? "macOS"
        case .window(let w):     return w.subtitle
        // App：「应用 · 18 个进程」；单独的进程：「PID 123 · 命令行」——十几个 node 时只看名字分不出谁是谁，
        // 命令行是认它的依据。端口不在这里，在名字旁边的胶囊上（`PortBadge`）
        case .process(let p):
            if p.isApp {
                return [L10n.t("应用", "App"), p.memberCount > 1 ? L10n.t("\(p.memberCount) 个进程", "\(p.memberCount) processes") : nil]
                    .compactMap { $0 }.joined(separator: " · ")
            }
            return ["PID \(p.pid)", p.commandLine.isEmpty ? (p.path as NSString).abbreviatingWithTildeInPath : p.commandLine]
                .joined(separator: " · ")
        case .pluginItem(let r): return r.subtitle ?? ""
        // 所在位置（家目录写成 ~，iCloud 云盘写「iCloud 云盘」），同名文件靠它分
        case .file(let f):       return f.folder
        case .path(let f):       return (f.path as NSString).abbreviatingWithTildeInPath
        case .command, .openWith, .selection, .selectionOpener, .calculation, .pluginAction: return ""
        }
    }

    /// 副标题末尾接「运行中 ●」：开着的 App（哪张表里都一样，原来「全部」里是行尾呼吸的绿点）、小程序（开着才有窗口）。
    private var showsRunning: Bool {
        switch row {
        case .app: return appRunning
        case .window(let w): return w.kind == .miniProgram
        default: return false
        }
    }

    /// 曾把已关闭 / 历史的行压成灰字以示「找回」；有了模式标签和分组头之后是双重标记，
    /// 只剩可读性变差，2026-09-26 和其他行统一。现在只有退出了的进程压暗（留在原位，下次重排才拿掉）。
    private var dimmed: Bool { processExited }

    private var isTab: Bool {
        if case .tab = row { return true }
        return false
    }

    /// 「最近使用」里 App 行第二行开头那个词：网页应用和普通 App 分开写。
    private static func appKind(_ app: AppEntry) -> String {
        app.webApp == nil ? L10n.t("应用", "App") : L10n.t("网页应用", "Web App")
    }

    private static func host(of url: String) -> String {
        guard var host = URL(string: url)?.host else { return "" }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host.count > 40 ? "…" + host.suffix(38) : host
    }

    var body: some View {
        HStack(spacing: kSearchIconGap) {
            SearchRowIcon(row: row, icon: icon, searchBrowser: searchBrowser, compact: compact,
                          browserBadge: compact ? nil : browserBadge)
                .opacity(dimmed ? 0.55 : 1)

            if case .calculation(let calculation, _) = row, !compact {
                calculationText(calculation)
            } else {
                textColumn
            }

            trailing
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(.horizontal, kSearchRowInset)
        .frame(height: searchRowHeight(row, compact: compact))
        .background {
            RoundedRectangle(cornerRadius: kSearchHighlightRadius, style: .continuous)
                .fill(selected ? (scheme == .dark ? Color.white.opacity(0.20)
                                                  : Color.black.opacity(0.10))
                               : Color.clear)
        }
        .contentShape(Rectangle())
        // 右键正路在面板层拦（见 TabSearchPanel 的鼠标监视器）；鼠标还没被行认到时右键会漏到这里，
        // 兜一下别让它当成左键打开那一项（之前右键 = 左键，直接打开了）
        .onTapGesture { Self.isSecondaryClick ? onSecondaryClick() : onPick() }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                onPointer(true)
                let point = NSEvent.mouseLocation
                if let last = lastMouseScreenPoint,
                   abs(point.x - last.x) > 1 || abs(point.y - last.y) > 1 {
                    onHover()
                }
                lastMouseScreenPoint = point
            case .ended:
                hovering = false
                onPointer(false)
                lastMouseScreenPoint = nil
            @unknown default:
                break
            }
        }
    }

    /// 标题 + 副标题两行（操作列表里只有标题）。
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: compact ? 13 : 13.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(destructive ? Color(nsColor: .systemRed)
                                     : dimmed ? Color.primary.opacity(0.55)
                                     : (selected ? Color.primary : Color.primary.opacity(0.85)))
                if case .tab(let item) = row, item.tab.pinned == true {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.20))
                }
                if case .process(let p) = row, !p.ports.isEmpty {
                    PortBadge(ports: p.ports)
                }
                if case .pluginItem(let r) = row, let badge = r.badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            if !compact, showsRunning {
                // 开着的 App、小程序：「应用 · 运行中 ●」，灰点「·」分隔、绿点在最后（用户 2026-09-29 定的，
                // 试过「应用 · ● 运行中」两个点挨着、「应用 ● 运行中」都不要）。有访达注释放中间，绿点总在行尾。
                // 5pt 和小字的小写高度相当；不呼吸：开着的 App 一列十来个，一起呼吸太抢眼
                HStack(spacing: 4) {
                    Text((subtitle.isEmpty ? "" : subtitle + " · ") + L10n.t("运行中", "Running"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Circle()
                        .fill(Color(nsColor: .systemGreen))
                        .frame(width: 5, height: 5)
                }
                .font(.system(size: 11))
                .foregroundStyle(Color.primary.opacity(dimmed ? 0.32 : 0.42))
            } else if !compact, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(dimmed ? 0.32 : 0.42))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 计算结果那一行：上面小字是算式，下面大字是结果（照 Spotlight）。算式太长省略中间、留住末尾的「=」，
    /// 结果太长缩小字号；数字等宽，边打边算时不左右跳。
    private func calculationText(_ calculation: Calculation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(calculation.expression + " =")
                .font(.system(size: 12))
                .foregroundStyle(Color.primary.opacity(0.45))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(calculation.display)
                .font(.system(size: 26, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var trailing: some View {
        if armed {
            Text(L10n.t("再按 ↩ 确认", "Press ↩ again to confirm"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(nsColor: .systemRed))
        } else if let quickKey {
            Keycap(label: "⌘\(quickKey)")
        } else if hovering, isTab, closable {
            // hover 到活标签：行尾的时间换成 ✕，点它关掉这个标签，面板不关
            // 右键 ✕ 不关标签（之前会直接关掉），和右键行一样进操作
            Button(action: { Self.isSecondaryClick ? onSecondaryClick() : onClose() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(0.10)))
            }
            .buttonStyle(.plain)
            .help(L10n.t("关闭标签", "Close tab"))
        } else {
            // 行尾只放时间和状态，不写分类名（用户 2026-11-23 定的统一写法：分类由分组头、混排段由副标题开头说）。
            // 时间一律「x 前」，含义按分类固定：标签 / App / 窗口是离开它多久了，最近关闭是关闭时间，历史是访问时间，
            // 文件是打开时间。浏览器图标在行首角标上，Profile 名写在这里（混排段里写在第二行）
            if let profileBadge, !mixed {
                Text(profileBadge)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.primary.opacity(0.45))
                    .lineLimit(1)
            }
            switch row {
            case .tab(let item):
                if duplicates > 1 {
                    Text(L10n.t("重复", "Duplicate"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .help(L10n.t("还开着 \(duplicates - 1) 个同样的页面，⌘↩ 可以一起关掉",
                                     "\(duplicates - 1) more tab(s) with this page are open; ⌘↩ closes them"))
                }
                if isCurrent {
                    Text(L10n.t("当前", "Current"))
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.30))
                } else if let ago = leftAgo ?? item.tab.relativeLastAccessed {
                    Text(ago)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.30))
                }
            case .closed(let entry):
                if let ago = relativeTime(msEpoch: entry.closedAt) {
                    Text(ago)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.30))
                }
            case .url:
                Image(systemName: "return")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.30))
            case .bookmark:
                EmptyView()
            case .history(let h):
                if let ago = relativeTime(msEpoch: h.lastVisitTime) {
                    Text(ago)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.30))
                }
            case .action, .opener, .path:
                Image(systemName: "return")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.30))
            case .folder:
                // 回车会用哪个 App 开：画它的图标（换一个走 ⌘↩，底栏写着）
                if let opener = defaultOpener, let appIcon = defaultOpenerIcon {
                    Image(nsImage: appIcon.image).resizable().scaledToFit()
                        .frame(width: 18, height: 18)
                        .help(opener.name)
                }
            case .app, .window:
                // 前台那个 App（小程序）和当前标签一样标「当前」；开没开着写在第二行
                if isCurrent {
                    Text(L10n.t("当前", "Current"))
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.30))
                } else if let leftAgo {
                    Text(leftAgo)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.30))
                }
            case .process(let p):
                if processExited {
                    Text(L10n.t("已退出", "Exited"))
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.45))
                } else if processEnding {
                    Text(p.isApp ? L10n.t("正在退出", "Quitting") : L10n.t("正在结束", "Killing"))
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.45))
                } else {
                    // 照活动监视器 / Raycast：CPU 和内存两列，数字等宽、右对齐，上下行对得齐
                    HStack(spacing: 12) {
                        ProcessMetric(symbol: "cpu", text: ProcessCatalog.formatCPU(p.cpu), width: 46)
                        ProcessMetric(symbol: "memorychip", text: ProcessCatalog.formatMemory(p.memory), width: 62)
                    }
                }
            case .pluginItem(let r):
                PluginRowTrailing(row: r)
            case .file(let f):
                if let ago = relativeTime(msEpoch: f.lastUsed.timeIntervalSince1970 * 1000) {
                    Text(ago)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.30))
                }
            // 插件的命令：分在哪一类由分组头说，行尾不再写「命令」（用户 2026-11-23：面板里没有「命令」这个说法）
            case .appCommand, .command, .openWith, .selection, .selectionOpener, .calculation, .pluginAction:
                EmptyView()
            }
        }
    }
}

/// 插件列表一行的行尾：迷你走势线、数值、涨跌胶囊（股票的现价和涨跌幅）、「x 前」。数字等宽，上下行对得齐。
private struct PluginRowTrailing: View {
    let row: PluginRow

    var body: some View {
        HStack(spacing: 10) {
            if row.spark.count >= 2 {
                Sparkline(points: row.spark, color: Color(nsColor: PluginColors.nsColor(row.tone == .secondary ? .plain : row.tone)))
                    .frame(width: 56, height: 20)
            }
            if let zone = row.clock {
                PluginClockText(zone: zone)
            } else if let value = row.value {
                Text(value)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .frame(minWidth: 58, alignment: .trailing)
            }
            if let detail = row.detail {
                let color = Color(nsColor: PluginColors.nsColor(row.tone))
                Text(detail)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color)
                    .frame(minWidth: 58)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(row.tone == .up || row.tone == .down ? color.opacity(0.12) : Color.primary.opacity(0.06)))
            }
            // 同面板里其他列表的「x 前」（标签、App、文件）：浅灰小字，不垫底
            if let time = row.time, let ago = relativeTime(msEpoch: time) {
                Text(ago)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.primary.opacity(0.30))
            }
        }
    }
}

/// 插件行尾走的钟（`PluginRow.clock`）：样子同 value，跟着 `PluginClock` 每秒换一次字。
private struct PluginClockText: View {
    let zone: TimeZone
    @ObservedObject private var clock = PluginClock.shared

    var body: some View {
        Text(PluginClock.text(clock.now, in: zone))
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.primary.opacity(0.85))
            .frame(minWidth: 58, alignment: .trailing)
    }
}

/// 迷你走势线：一条折线 + 起点那条虚线（昨收 / 开盘的位置），点数最多 `PluginRow.maxSpark`。
private struct Sparkline: View {
    let points: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let low = points.min() ?? 0
            let high = points.max() ?? 0
            let span = max(high - low, abs(high) * 0.0001, 0.000001)
            let y = { (v: Double) -> CGFloat in geo.size.height - 1 - CGFloat((v - low) / span) * (geo.size.height - 2) }
            let step = geo.size.width / CGFloat(max(points.count - 1, 1))
            Path { path in
                path.move(to: CGPoint(x: 0, y: y(points[0])))
                path.addLine(to: CGPoint(x: geo.size.width, y: y(points[0])))
            }
            .stroke(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 0.6, dash: [2, 2]))
            Path { path in
                for (index, value) in points.enumerated() {
                    let point = CGPoint(x: CGFloat(index) * step, y: y(value))
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
        }
    }
}

/// 插件列表的行首：彩色圆角方块 + 一两个字（沪 / 深 / 港 / 美），同 ActionTile 的形状。
private struct PluginTextTile: View {
    let text: String
    let tint: Color
    let side: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom))
            .frame(width: side, height: side)
            .overlay(Text(text)
                .font(.system(size: side * (text.count > 1 ? 0.4 : 0.52), weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(.white))
    }
}

/// 插件命令（窗口命令、锁屏）和没带图标的插件：插件那种块上画符号。
struct PluginSymbolTile: View {
    let symbol: String
    let tint: Color
    let side: CGFloat

    /// 插件的东西一律是插件那种块（中性底 + 彩色符号），和系统的 ActionTile（彩色底 + 白符号）反过来
    var body: some View {
        PluginIconTile(icon: nil, symbol: symbol, tint: tint, side: side)
    }
}

/// 操作图标的颜色。四种主色：拷贝灰、显示蓝、重新加载绿、删除和退出类红；置顶 / 收藏橙。
enum ActionTint {
    case gray, blue, green, orange, red

    var color: Color {
        switch self {
        case .gray:   return Color(nsColor: .systemGray)
        case .blue:   return Color(nsColor: .systemBlue)
        case .green:  return Color(nsColor: .systemGreen)
        case .orange: return Color(nsColor: .systemOrange)
        case .red:    return Color(nsColor: .systemRed)
        }
    }
}

/// 操作图标：圆角方块 + 白色实心符号，照系统设置侧栏（用户 2026-10-26 选的方案 B）。原来是灰色细线符号，
/// 和彩色实心的 App 图标排在同一列，一个有体积一个没有，用户原话「和 App icon 一起对比的时候更显得丑」。
/// 方块和 App 图标同形状、同大小，整列读起来是一样的东西。
struct ActionTile: View {
    let symbol: String
    let tint: ActionTint
    let side: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [tint.color.opacity(0.85), tint.color], startPoint: .top, endPoint: .bottom))
            .frame(width: side, height: side)
            .overlay(Image(systemName: symbol)
                .font(.system(size: side * 0.56, weight: .semibold))
                .foregroundStyle(.white))
    }
}

/// 进程在监听的端口：名字旁边一个胶囊「端口 8086」（用户 2026-10-26：原来副标题里一个「:8086」，
/// 搜 8086 搜得到却看不出哪里写着端口）。最多写 3 个，多的「+N」。样子同标签行尾的「重复」。
private struct PortBadge: View {
    let ports: [UInt16]

    var body: some View {
        let shown = ports.prefix(3).map(String.init).joined(separator: L10n.listSeparator)
            + (ports.count > 3 ? " +\(ports.count - 3)" : "")
        Text(ports.count == 1 ? L10n.t("端口 \(shown)", "Port \(shown)") : L10n.t("端口 \(shown)", "Ports \(shown)"))
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.primary.opacity(0.6))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .fixedSize()
    }
}

/// 进程行尾的一列数：小图标 + 等宽数字，固定宽度右对齐（上下行的数对得齐）。
private struct ProcessMetric: View {
    let symbol: String
    let text: String
    let width: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10))
            Text(text)
                .font(.system(size: 11).monospacedDigit())
                .frame(minWidth: width, alignment: .trailing)
        }
        .foregroundStyle(Color.primary.opacity(0.55))
    }
}

// MARK: - 承载面板

/// 能拿 key 但**不激活 App** 的面板。
///
/// 和切换器浮层的红线不冲突：那条红线是为了测 Ctrl 松开的时机，而搜索面板由
/// 一次性快捷键唤出，没有「按住」这回事。`.nonactivatingPanel` + canBecomeKey 让
/// 键盘输入进面板、浏览器仍是前台 App —— 菜单栏不会切成我们的、浏览器窗口
/// 也不会退到后面，关掉面板键盘焦点自动回到浏览器。
/// 拖面板时离对齐位置多近就吸过去。
private let kSearchSnapDistance: CGFloat = 8

/// 拖面板时的对齐辅助线：一个不接鼠标的透明窗口，铺在基准（浏览器窗口 / 屏幕）上、
/// 压在面板下面，只在吸住的那一刻画线。
@MainActor
private final class SearchPanelGuides {
    private var window: NSPanel?
    private let lines = GuideLinesView()

    func show(verticalX: CGFloat?, horizontalY: CGFloat?, in area: NSRect, below panel: NSWindow) {
        guard verticalX != nil || horizontalY != nil else { hide(); return }
        let window = self.window ?? make()
        if window.frame != area { window.setFrame(area, display: false) }
        lines.verticalX = verticalX.map { $0 - area.minX }
        lines.horizontalY = horizontalY.map { $0 - area.minY }
        lines.needsDisplay = true
        window.order(.below, relativeTo: panel.windowNumber)
    }

    func hide() { window?.orderOut(nil) }

    private func make() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = lines
        self.window = window
        return window
    }
}

private final class GuideLinesView: NSView {
    var verticalX: CGFloat?
    var horizontalY: CGFloat?

    /// 灰色 1.5pt 虚线，照 PasteMemo 快捷面板的吸附线（用户 2026-09-27 点名；第一版是 1pt 强调色实线）。
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(NSColor.gray.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        if let x = verticalX {
            ctx.move(to: CGPoint(x: x, y: bounds.minY))
            ctx.addLine(to: CGPoint(x: x, y: bounds.maxY))
            ctx.strokePath()
        }
        if let y = horizontalY {
            ctx.move(to: CGPoint(x: bounds.minX, y: y))
            ctx.addLine(to: CGPoint(x: bounds.maxX, y: y))
            ctx.strokePath()
        }
    }
}

private final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class TabSearchPanel {

    let model = TabSearchModel()

    /// 面板**常驻**，启动时就建好（`warmUp`），之后每次 show 复用。
    ///
    /// 照 PasteMemo 快捷面板的做法：SwiftUI 首次布局、玻璃首次实例化、输入框首次
    /// 建 field editor 这些一次性开销和抖动全在启动时的离屏预热里发生，用户按 ⌘E
    /// 看到的永远是「第二次」。第一版每次 show 新建、close 销毁，首次打开输入框下方
    /// 会闪一块空白（2026-09-26 用户反馈），demo 复现不出，改成常驻后消失。
    private var panel: NSPanel?
    private var hostingView: NSHostingView<TabSearchView>?
    private let fieldHandle = SearchFieldHandle()
    private var monitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    /// 面板顶边的屏幕 y。行数变了面板只从底部伸缩，顶边不动。
    private var topY: CGFloat = 0
    private var visibleFrame = NSRect.zero
    private var shown = false
    /// 本轮是跨浏览器搜索：贴屏幕居中偏上，不再依赖浏览器窗口定位。
    private var isGlobal = false
    /// 本轮定位的基准（浏览器窗口，跨浏览器时是屏幕）和默认顶边。拖动时的辅助线就画在
    /// 「基准的水平中线」和「默认顶边」这两条上 —— 对上了就是回到默认位置。
    private var anchorFrame = NSRect.zero

    /// 上一轮关面板时的现场。90 秒内、上次没选任何东西就关的（Esc、点到别处、再按一次
    /// 快捷键），重开时回到原来的输入、模式、选中项、滚动位置，输入整段选中（接着找就按
    /// 方向键，重新搜直接打字覆盖）；选定了东西 / 执行了操作才关的、或超过 90 秒的，从头开始
    ///（照 Raycast 的「回到根」，用户 2026-09-27 定的）。⌘E 和 ⌥Space 各算各的。
    private struct Session {
        let closedAt: Date
        let completed: Bool
        let global: Bool
        let query: String
        let mode: SearchMode
        let cursorID: String?
        let scrollY: CGFloat
        /// 停在主列表之上的哪一层（进程列表、操作列表、打开方式），nil = 主列表
        let subState: TabSearchModel.SubState?
    }
    private var lastSession: Session?
    private var closingAfterPick = false
    private static let restoreWindow: TimeInterval = 90
    private var defaultTopY: CGFloat = 0
    private let guides = SearchPanelGuides()

    var isVisible: Bool { shown }

    /// 面板关掉了（无论哪种方式）。event tap 靠它收回「键盘归面板」的标志。
    var onClose: (() -> Void)?

    /// 用户选定了一项。面板已关。
    var pickHandler: ((SearchPick) -> Void)?
    /// 用户要在面板里关掉一个活标签（参数 item.id）。面板不关。
    var closeHandler: ((String) -> Void)?
    /// 底栏「扩展需要更新」点下去做什么（MRUController 接：文件换好了打开扩展页，没换成去官网说明）。
    var extensionUpdateHandler: (() -> Void)?
    /// 「操作」列表里选了一项（默认动作除外，那个走 pickHandler）。`staysInPanel` 的
    /// 那几项调用时面板还开着、已退回原列表；其余面板已关。
    var commandHandler: ((RowCommand, SearchRow) -> Void)?
    /// 面板里按了 ⌘,：面板已关，去开设置。
    var openSettingsHandler: (() -> Void)?
    /// 选了「打开方式…」命令：面板还开着，MRUController 去读访达选中项，读回来调 `showOpenWith`。
    var openWithHandler: (() -> Void)?
    /// 「结束进程…」的采样（列表开着才跑）。
    private let processMonitor = ProcessMonitor()
    /// 「最近文件…」的 Spotlight 查询（进列表时查一次）。
    private let recentFileLoader = RecentFileLoader()
    /// 最近文件 ⌘↩ 里选了「打开方式…」：面板还开着，MRUController 去查能打开它的 App，查回来调 `showOpenWith`。
    var fileOpenWithHandler: ((RecentFile) -> Void)?

    /// 结束一个进程 / 退出一个 App（已经确认过了）。
    ///
    /// App：面板关掉，退没退用 toast 说（用户 2026-10-26 要的）。等它真退了才说「已退出」——
    /// 它可能在问要不要保存，提前说是撒谎（同「打开」的 toast 等 completion 那条）；5 秒还没退就照实说。
    ///
    /// 单独的进程：面板不关（一次清掉几个 node 不用反复开），结果在那一行上看：发出去了写「正在结束」，
    /// 下一次采样不见了就「已退出」；5 秒后还活着给提示去用强制结束。
    private func endProcess(_ item: ProcessItem, force: Bool) {
        if item.isApp {
            closingAfterPick = true
            close()
            Self.quitApp(item, force: force)
            return
        }
        switch ProcessEnder.end(item, force: force) {
        case .sent:
            model.markProcessEnding(item.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.model.endingProcesses.contains(item.id) else { return }
                self.model.unmarkProcessEnding(item.id)
                guard !item.isApp, ProcessEnder.isAlive(item) else { return }
                Toast.show(L10n.t("「\(item.name)」还没退出", "“\(item.name)” is still running"),
                           detail: L10n.t("⌘↩ 里可以强制结束。", "Use Force Kill in the ⌘↩ actions."), kind: .info)
            }
        case .gone:
            model.markProcessExited(item.id)
        case .denied:
            Toast.show(L10n.t("没有权限结束「\(item.name)」", "No permission to kill “\(item.name)”"), kind: .failure)
        case .failed:
            Toast.show(L10n.t("没能结束「\(item.name)」", "Couldn't kill “\(item.name)”"), kind: .failure)
        }
    }

    /// 退出 App（面板已经关了），结果全走 toast（和状态栏菜单结束进程同一份，`ProcessEnder.endReporting`）。
    private static func quitApp(_ item: ProcessItem, force: Bool) {
        ProcessEnder.endReporting(item, force: force)
    }

    /// 状态栏「结束进程 ▸」里的「在快捷搜索里打开」：面板（已经开着）直接进进程列表。
    func openProcessList() {
        guard shown else { return }
        if model.actionTarget != nil { model.leaveActions() }
        model.leavePluginList()
        model.leaveRecentFiles()
        model.showProcesses()
    }

    /// 状态栏插件子菜单里的「在快捷搜索里打开」：面板（已经开着）直接进那个插件的列表。
    func openPluginList(_ id: String) {
        guard shown else { return }
        if model.actionTarget != nil { model.leaveActions() }
        model.leaveProcesses()
        model.leaveRecentFiles()
        if model.pluginListID != id {
            model.leavePluginList()
            model.showPluginList(id)
        }
    }

    /// 输入框换成这段文字、光标放到最后，当用户自己改的输入（列表回到顶）。先改输入框再改模型：
    /// 模型一变 SwiftUI 会把它写回输入框，那时两边已经一样，不会再动光标。
    private func replaceQuery(with text: String) {
        if let field = fieldHandle.field {
            field.stringValue = text
            (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        model.query = text
        model.noteUserEdit()
    }

    /// 列表换成能打开访达选中项目的 App（面板已经收起就不管了）。
    func showOpenWith(_ selection: FileSelection, openers: [OpenerApp]) {
        guard shown else { return }
        model.showOpenWith(selection, openers: openers)
    }
    /// 输入变了（已去首尾空白）。MRUController 拿它去问扩展要历史记录。
    var queryHandler: ((String) -> Void)? {
        didSet { model.onQueryChange = queryHandler }
    }
    /// 模式切换了。历史记录模式要去问扩展要最近的。
    var modeHandler: ((SearchMode) -> Void)? {
        didSet { model.onModeChange = modeHandler }
    }
    var currentMode: SearchMode { model.mode }

    /// 扩展回了某个查询的历史记录。
    func setHistory(_ items: [HistoryInfo], for query: String) {
        guard shown else { return }
        model.setHistory(items, for: query)
    }

    init() {
        model.onPick = { [weak self] row in
            guard let self else { return }
            // 进程列表里的行和它操作里的「退出 / 结束」「强制…」：第一下只「上膛」，再按一次才动手；
            // 在操作列表里的先退回进程列表。App 退出后关面板走 toast，单独的进程结果在那一行上看
            if let request = self.model.processRequest(row) {
                guard self.model.confirmTwice(row) else { return }
                if self.model.actionTarget != nil { self.model.leaveActions() }
                self.endProcess(request.item, force: request.force)
                return
            }
            // 操作列表里的一项：默认动作等于选定那一行本身；删除类留在面板里（先退回
            // 原列表再执行，数据刷新后列表原地收缩）；其余关面板再执行。
            if case .command(let command, let target) = row {
                if command == .primary { self.model.onPick?(target); return }
                // 最近文件的「打开方式…」：面板不关，列表换成能打开它的 App。查 App 要一会儿（近 100ms），
                // 查完再从操作列表换过去：先退回文件列表再等的话，这一下里按回车会用默认 App 打开它
                if command == .openWithApp, case .file(let file) = target {
                    self.fileOpenWithHandler?(file)
                    return
                }
                // 用结果接着算：面板不关，输入框换成结果、光标放到最后
                if command == .continueCalculation, case .calculation(let calculation, _) = target {
                    self.model.leaveActions()
                    self.replaceQuery(with: calculation.plain)
                    return
                }
                if command.staysInPanel {
                    self.model.leaveActions()
                    self.commandHandler?(command, target)
                } else {
                    let handler = self.commandHandler
                    self.closingAfterPick = true
                    self.close()
                    handler?(command, target)
                }
                return
            }
            // 计算结果：回车就是拷贝（和 ⌘↩ 里的「拷贝结果」同一条路）
            if case .calculation = row {
                let handler = self.commandHandler
                self.closingAfterPick = true
                self.close()
                handler?(.copyResult, row)
                return
            }
            // 重启、关机、退出所有 App、清空废纸篓：第一下只「上膛」（那一行标红写「再按 ↩ 确认」），再按一次才做
            if case .appCommand(let command, _) = row, command.confirms {
                guard self.model.confirmTwice(row) else { return }
            }
            // 记住「这个输入选了它」，下次同样的输入它往前排；首页「推荐」另记一份（没输入时点的也算）
            if let identity = row.memoryIdentity {
                SearchMemory.shared.record(query: self.model.baseQuery, identity: identity)
                if let entry = row.suggestionEntry {
                    self.model.suggestions?.record(identity: identity, kind: entry.kind, title: entry.title)
                }
            }
            // 「打开方式…」：面板不关，去读访达里选中的项目，读回来列表换成能打开它的 App
            if case .appCommand(let command, _) = row, case .openWith = command.action {
                self.openWithHandler?()
                return
            }
            // 「结束进程…」：面板不关，列表换成进程
            if case .appCommand(let command, _) = row, case .processes = command.action {
                self.model.showProcesses()
                return
            }
            // 「最近文件…」：面板不关，列表换成最近打开过的文件（上次查到的先画上）
            if case .appCommand(let command, _) = row, case .recentFiles = command.action {
                self.model.showRecentFiles(cached: self.recentFileLoader.cached)
                return
            }
            // 插件的列表（股票…）：面板不关，列表换成插件给的行
            if case .appCommand(let command, _) = row, case .pluginList(let id) = command.action {
                self.model.showPluginList(id)
                return
            }
            // 插件列表的一行（回车 = 它的第一个动作）/ ⌘↩ 里的一个动作。做完面板不关的（加入 / 移出自选）
            // 原地刷新；否则先关面板再做（打开网页：面板关了键盘焦点才回得去）
            let pluginTarget: (PluginRowAction, PluginRow)? = {
                switch row {
                case .pluginItem(let r): return r.actions.first.map { ($0, r) }
                case .pluginAction(let a, let r): return (a, r)
                default: return nil
                }
            }()
            if case .pluginItem = row, pluginTarget == nil { return }
            if let (action, target) = pluginTarget {
                if action.enters {
                    if case .pluginAction = row { self.model.leaveActions() }
                    self.model.enterPluginScope(action, on: target)
                } else if action.stays {
                    if case .pluginAction = row { self.model.leaveActions() }
                    self.model.performPluginAction(action, on: target)
                } else {
                    // 不算「选定了东西」：插件列表是个看了又看的地方（股票），90 秒内重开要回到这里，
                    // 不像打开一个标签那样做完就结束（用户 2026-11-06：打开行情页后再按快捷键回到了首页）
                    self.close()
                    self.model.performPluginAction(action, on: target)
                }
                return
            }
            // 先关面板再切：关面板会把 key 还给浏览器，切换命令随后到达时
            // 焦点已经在它那边了。
            let pick = self.pickHandler
            self.closingAfterPick = true
            self.close()
            switch row {
            case .tab(let item):     pick?(.tab(item))
            case .closed(let entry): pick?(.closed(entry))
            case .url(let url, let into): pick?(.url(url, into: into))
            case .bookmark(let bm):  pick?(.bookmark(bm))
            case .history(let h):    pick?(.history(h))
            case .action(let a):     pick?(.action(a))
            case .folder(let f):     pick?(.folder(f, nil))
            case .opener(let o, let f): pick?(.folder(f, o))
            case .openWith(let o, let target):
                if let url = target.pageURL { pick?(.openWith(url, o)) }
            case .selectionOpener(let o, let s): pick?(.openSelection(s, o))
            case .selection:         break   // 只当二级的 target，不会被选中
            case .app(let a):        pick?(.app(a))
            case .appCommand(let c, let a): pick?(.appCommand(c, a))
            case .window(let w):     pick?(.window(w))
            case .command:           break   // 上面已处理
            case .process:           break   // 上面已处理
            case .calculation:       break   // 上面已处理
            case .pluginItem, .pluginAction: break   // 上面已处理
            case .file(let f):       pick?(.file(URL(fileURLWithPath: f.path, isDirectory: false)))
            case .path(let f):       pick?(.file(URL(fileURLWithPath: f.path, isDirectory: f.isDirectory)))
            }
        }
        // 搜索记忆和推荐由 MRUController 接，离线测试和官网样例不读用户数据。
        // 进程列表开着才采样，关了就停
        model.onProcessesChange = { [weak self] open in
            guard let self else { return }
            if open { self.processMonitor.start() } else { self.processMonitor.stop() }
        }
        processMonitor.onUpdate = { [weak self] items, members in
            self?.model.setProcesses(items, members: members)
        }
        // 最近文件：进列表查一次 Spotlight，退出、关面板就把还在查的那次作废
        model.onRecentFilesChange = { [weak self] open in
            guard let self else { return }
            guard open else { self.recentFileLoader.cancel(); return }
            self.recentFileLoader.load(iCloudName: L10n.t("iCloud 云盘", "iCloud Drive")) { [weak self] files, ms in
                log("📄 recent files: \(files.map { "\($0.count)" } ?? "query failed") in \(ms) ms")
                self?.model.setRecentFiles(files)
            }
        }
        model.onCloseTab = { [weak self] itemID in self?.closeHandler?(itemID) }
        model.onExtensionUpdateTap = { [weak self] in
            self?.closingAfterPick = true
            self?.close()
            if let handler = self?.extensionUpdateHandler {
                handler()
            } else {
                NSWorkspace.shared.open(URL(string: "https://www.lifedever.com/TabFlick/install-extension.html")!)
            }
        }
        model.onContentHeightChange = { [weak self] height in self?.resizeToContent(height) }
        fieldHandle.onCommit = { [weak self] in
            guard let self else { return }
            self.model.noteUserEdit()
            if let pending = self.pendingContentHeight { self.resizeToContent(pending) }
        }
    }

    /// 列表底下的 NSScrollView（SwiftUI ScrollView 的实体）。
    private var listScrollView: NSScrollView? {
        guard let root = hostingView else { return nil }
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let scrollView = view as? NSScrollView { return scrollView }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }

    private func setListScrollOffset(_ y: CGFloat) {
        guard let scrollView = listScrollView else { return }
        let clip = scrollView.contentView
        let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }

    /// 启动时调用：在屏幕外把面板整棵建出来并画一遍，然后收起。
    func warmUp() {
        guard panel == nil else { return }
        let panel = buildPanel()
        panel.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
        log("🔍 tab search panel warmed up")
    }

    func show(items: [SwitcherItem], closed: [ClosedTab], bookmarks: [BookmarkInfo],
              folders: [FavoriteFolder] = [], apps: [AppEntry] = [], openers: [OpenerApp] = [],
              siteSearches: [SiteSearch], modes: [SearchMode], allEmptyContent: EmptyContent = .tabs,
              windows: [AppWindow] = [], recent: [SearchRow] = [], recentLeftAt: [String: Double] = [:],
              icons: [String: IconInfo],
              global: Bool = false, showBrowserBadges: Bool = false, searchBrowser: String? = nil,
              globalCurrent: String? = nil) {
        if shown { close() }
        isGlobal = global
        model.siteSearches = siteSearches
        model.allEmptyContent = allEmptyContent
        model.modes = modes
        model.showBrowserBadges = showBrowserBadges
        model.searchBrowser = searchBrowser
        model.isGlobal = global
        model.globalCurrentID = global ? globalCurrent : nil
        // 此刻浏览器还是前台、还没有任何我们的窗口拿 key，读到的就是用户正在用的输入源
        let inputSource = Self.currentInputSourceID()
        let restore = lastSession.flatMap { session -> Session? in
            guard !session.completed, session.global == global,
                  Date().timeIntervalSince(session.closedAt) < Self.restoreWindow else { return nil }
            return session
        }
        lastSession = nil
        model.clearActions()   // 上一轮停在操作列表里就关了的话，这次从主列表开始
        model.query = ""
        model.resetMode()   // 上一轮停在别的模式的话回到第一个
        if let restore {
            if modes.contains(restore.mode) { model.select(restore.mode) }
            model.query = restore.query
        }
        model.icons = icons
        model.setItems(items, closed: closed, bookmarks: bookmarks,
                       folders: folders, apps: apps, openers: openers, windows: windows, recent: recent,
                       recentLeftAt: recentLeftAt, keepCursor: false)
        if let restore, let id = restore.cursorID,
           let index = model.rows.firstIndex(where: { $0.id == id }) {
            model.setCursor(index, source: .mouse)   // 不触发自动滚动，滚动位置下面单独还原
        }
        // 上次停在更深的一层：一层层进去（滚动位置记的就是那一层的）
        if let sub = restore?.subState { model.restore(sub) }
        // 面板常驻，列表底下那个 NSScrollView 还停在上一轮滚到的位置；游标重算后若刚好和
        // 上一轮同一个下标（都是第 1 行），「游标变了才滚」那条不触发，选中项就在视野外
        setListScrollOffset(restore?.scrollY ?? 0)
        // ⌘E 唤出时 ⌘ 多半还按着，角标要立刻出现，不等下一次 flagsChanged
        model.commandHeld = NSEvent.modifierFlags.contains(.command)
        // ⌥ 反过来：⌥Space 唤出时 ⌥ 还按着，照读的话每次打开都先闪一下版本号。只认打开之后按下的
        model.optionHeld = false
        present(inputSource: inputSource)
        if let restore {
            // 输入整段选中：接着找按方向键，重新搜直接打字就覆盖掉。显示的是停在的那一层的输入
            if !model.query.isEmpty, let field = fieldHandle.field {
                field.stringValue = model.query
                field.currentEditor()?.selectAll(nil)
            }
            // 新数据的行要等下一轮布局才排好，滚动位置那时再还原一次
            let y = restore.scrollY
            DispatchQueue.main.async { [weak self] in self?.setListScrollOffset(y) }
        }
    }

    /// 面板开着时数据变了（MRU 推送 / 在面板里关了标签）。
    /// `animated` 给关标签用：那一行淡出、下面的行滑上来。
    func update(items: [SwitcherItem], closed: [ClosedTab], bookmarks: [BookmarkInfo],
                folders: [FavoriteFolder] = [], apps: [AppEntry] = [], openers: [OpenerApp] = [],
                windows: [AppWindow] = [], recent: [SearchRow] = [], recentLeftAt: [String: Double] = [:],
                icons: [String: IconInfo], animated: Bool = false) {
        guard shown else { return }
        model.icons = icons
        if animated {
            withAnimation(.easeOut(duration: 0.15)) {
                model.setItems(items, closed: closed, bookmarks: bookmarks,
                               folders: folders, apps: apps, openers: openers, windows: windows, recent: recent,
                               recentLeftAt: recentLeftAt)
            }
        } else {
            model.setItems(items, closed: closed, bookmarks: bookmarks,
                           folders: folders, apps: apps, openers: openers, windows: windows, recent: recent,
                           recentLeftAt: recentLeftAt)
        }
    }

    func close() {
        guard shown, let panel else { return }
        shown = false
        // 现场记的是主列表那一层（baseQuery）；先拿了再停进程列表、插件列表（不停的话股票每 5 秒取一次行情，
        // 面板关了还在后台一直取 —— 审查时抓到的）
        defer {
            model.closeProcesses()
            model.closePluginList()
            model.closeRecentFiles()
            model.cancelPathLookup()
            model.disarm()
        }
        lastSession = Session(closedAt: Date(), completed: closingAfterPick, global: isGlobal,
                              query: model.baseQuery, mode: model.mode,
                              cursorID: model.baseCursorID,
                              scrollY: listScrollView?.contentView.bounds.minY ?? 0,
                              subState: model.subState)
        closingAfterPick = false
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel.orderOut(nil)
        onClose?()
    }

    private func present(inputSource: String?) {
        if panel == nil { warmUp() }
        guard let panel else { return }

        // 贴着浏览器窗口水平居中、偏上（Spotlight 的位置）；拿不到窗口或跨浏览器时按屏幕。
        let defaultScreen = NSScreen.main ?? NSScreen.screens[0]
        let anchor = (isGlobal ? nil : ChromeWindowLocator.frontmostWindowFrame()) ?? defaultScreen.visibleFrame
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? defaultScreen
        visibleFrame = screen.visibleFrame
        anchorFrame = anchor
        defaultTopY = anchor.maxY - anchor.height * 0.16
        // 用户拖过就按拖到的位置（相对默认位置的偏移）；出界由 frame(for:) 夹回屏幕里
        let offset = Self.savedOffset
        topY = defaultTopY + offset.height

        let size = NSSize(width: kSearchPanelWidth, height: panelHeight(content: model.contentHeight))
        panel.setFrame(frame(for: size, midX: anchor.midX + offset.width), display: true)

        shown = true
        installMonitors(for: panel)
        panel.makeKeyAndOrderFront(nil)
        focusField(in: panel, inputSource: inputSource)
        if !OverlayPanel.usesGlassBackdrop { WindowShadow.applyStandardWindowShadow(to: panel) }
    }

    /// 把焦点交给输入框。输入源要在 makeFirstResponder **之前**钉成前台 App 正在用的
    /// 那个：系统开着「自动切换到文稿的输入法」时每个进程各记各的输入源，我们进程
    /// 第一次激活文本输入会被分配一个默认的，和浏览器里那个不一致就切一次，光标下
    /// 弹一下输入源指示器。
    private func focusField(in panel: NSPanel, inputSource: String?) {
        guard let field = fieldHandle.field else { return }
        if let editor = panel.fieldEditor(true, for: field) as? NSTextView {
            if let inputSource { editor.inputContext?.selectedKeyboardInputSource = inputSource }
            // 搜索框不需要 Writing Tools / 自动补全
            if #available(macOS 15.0, *) { editor.writingToolsBehavior = .none }
            editor.isAutomaticTextCompletionEnabled = false
        }
        panel.makeFirstResponder(field)
    }

    private func buildPanel() -> NSPanel {
        let size = NSSize(width: kSearchPanelWidth, height: panelHeight(content: model.contentHeight))
        let hosting = NSHostingView(rootView: TabSearchView(model: model, fieldHandle: fieldHandle,
                                                            onCancel: { [weak self] in
            self?.close()
        }))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.safeAreaRegions = []   // 标题栏不占内容空间（见下面 titled 的说明）
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        hosting.layer?.cornerRadius = OverlayPanel.panelCornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true

        // **必须是 .titled 而不是 .borderless**（2026-09-26 demo 逐个试过）：borderless
        // 面板一拿 key，WindowServer 就按整块矩形给它画 key 窗口的阴影 rim —— 屏上是
        // 四个直角 + 一圈深色描边 + 没有软阴影。`invalidateShadow`、先 orderFront 再
        // makeKey、orderOut 再上屏，全都没用。titled 窗口会登记自己的圆角形状，
        // 阴影就跟着圆角走；标题栏透明 + 隐藏 + fullSizeContentView 之后看不出区别。
        // 切换器浮层不受影响 —— 它永远不拿 key。
        let panel = SearchPanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                                backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        // titled 之后顶部那条（隐形的）标题栏区域默认可拖，面板不该被拖走
        panel.isMovable = false
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // 鼠标移动事件自己收、整块面板不透鼠标（2026-10-26 用户报的：鼠标在面板上移动，后面 Muxy 里
        // 跟着出悬浮效果）。面板不激活 App，后面那个 App 还是活跃的、它的窗口还当自己是 key；Tauri /
        // Electron 这类 App 会开「收鼠标移动事件」，WebKit 拿到坐标就画 hover，不管上面盖没盖着东西。
        // 这里两条是试探：鼠标移动事件优先给光标下面肯收的那个窗口的话，后面就收不到了。
        // ignoresMouseEvents 默认 false 但没显式设过时，透明像素那里鼠标事件会漏下去，显式设一次整块挡住
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = false
        panel.contentView = OverlayPanel.makeBackdrop(size: size, content: hosting)

        self.panel = panel
        self.hostingView = hosting
        return panel
    }

    private func installMonitors(for panel: NSPanel) {
        // ⌘ 按下 / 松开 → 行尾角标显隐；⌥ → App 行的版本号显隐
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let model = self?.model else { return event }
            model.commandHeld = event.modifierFlags.contains(.command)
            // 没变不写：@Published 每写一次整张列表重画一遍，按 ⇧ 这类无关的键别白画
            let option = event.modifierFlags.contains(.option)
            if model.optionHeld != option { model.optionHeld = option }
            return event
        }!)

        // ⌘1–⌘9 直选。↑↓ / 回车 / Esc 归输入框的 doCommandBy
        //（见 SearchField），这里只管带 ⌘ 的键 —— 输入法组字期间不会有这些组合。
        //
        // ⌘Q / ⌘W / ⌘, 也要在这里截住：面板是 key window，这些 key equivalent 会
        // 路由到**我们自己的**主菜单 —— 用户想退的是浏览器，退掉的却是 TabFlick。
        // 一律当作「关掉面板」，键本身吞掉，用户再按一次就到浏览器了。
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            // ⌘⌫ 不接管：那是删掉整段输入的键（用户 2026-09-26 点名），关标签只留 hover ✕
            guard mods == .command else { return event }
            // ⌘↩：展开游标那一行的操作（组字中不动，那时回车归输入法）
            if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                if !self.fieldHandle.isComposing { self.model.showActions() }
                return nil
            }
            guard let chars = event.charactersIgnoringModifiers else { return event }
            if let n = Int(chars), (1...kSearchQuickPickCount).contains(n) {
                self.model.quickPick(n - 1)
                return nil
            }
            if chars == "," {
                // ⌘,：关面板、开设置（用户 2026-09-26 要的）
                self.close()
                self.openSettingsHandler?()
                return nil
            }
            if ["q", "w"].contains(chars.lowercased()) {
                self.close()
                return nil
            }
            return event
        }!)

        // 拖动面板：输入框左边的放大镜、输入框里文字右边的空白（Raycast 的样子）。
        // 点在文字上照常放光标、拖选；双击放给输入框（选词）。
        // 右键 / 按住 ⌃ 点一行：选中它、进它的操作（和 ⌘↩ 一样，用户 2026-09-29 要的）。在面板层拦，
        // 不靠 SwiftUI 的点击回调：列表里右键会不会触发点击、触发时 currentEvent 还是不是它，都靠不住。
        // 事件吞掉，免得右键被当成左键打开那一项；操作列表里右键什么都不做（也吞掉，免得执行了操作）。
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self, event.window === self.panel,
                  event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return event }
            guard let index = self.model.pointerIndex, self.model.rows.indices.contains(index) else { return event }
            if self.model.actionTarget == nil {
                self.model.setCursor(index, source: .mouse)
                self.model.showActions()
            }
            return nil
        }!)

        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.panel, event.clickCount == 1,
                  self.isDragHandle(event.locationInWindow) else { return event }
            let onIcon = self.isLeftOfField(event.locationInWindow)
            if self.trackDrag() { return nil }
            if onIcon, self.model.inSubList {
                // 二级里那一格是「‹」：点一下返回（拖动照样拖面板）
                _ = self.model.escape()
            } else if let editor = self.fieldHandle.field?.currentEditor() as? NSTextView, !editor.hasMarkedText() {
                // 只是点了一下：和点在输入框空白处一样，光标放到末尾
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
            return nil
        }!)

        // 点到别处 / 切走 App：面板失去 key 就收起。
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// 内容高度变了：从底部伸缩，顶边和水平位置不动。
    ///
    /// **不做动画**：窗口 frame 动画期间每一帧都重新布局，输入框和列表跟着
    /// 整块抖（用户原话「整个框在抖动」）。Spotlight / Alfred 都是瞬时改高度，
    /// 观感就是「输入框下面的内容少了一截」。
    private var pendingContentHeight: CGFloat?

    private func resizeToContent(_ contentHeight: CGFloat) {
        guard let panel else { return }
        // 组字期间不动窗口（历史记录的回包这时候也可能到）：攒着，上屏后补
        if fieldHandle.isComposing { pendingContentHeight = contentHeight; return }
        pendingContentHeight = nil
        let size = NSSize(width: kSearchPanelWidth, height: panelHeight(content: contentHeight))
        guard size != panel.frame.size else { return }
        panel.setFrame(frame(for: size, midX: panel.frame.midX), display: true)
    }

    /// 当前选中的键盘输入源 id（如 com.tencent.inputmethod.wetype.pinyin）。
    private static func currentInputSourceID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    /// 这一下按在能拖面板的地方吗：输入框那一行里，输入框左边（放大镜），或者输入框里
    /// 已输入文字的右边。输入框右边是模式标签（点它切模式），不算。
    private func isDragHandle(_ point: NSPoint) -> Bool {
        guard let panel, let content = panel.contentView, let field = fieldHandle.field else { return false }
        let inWindow = content.convert(content.bounds, to: nil)
        guard point.y >= inWindow.maxY - kSearchFieldHeight, point.y <= inWindow.maxY else { return false }
        let fieldRect = field.convert(field.bounds, to: nil)
        if point.x < fieldRect.minX { return true }
        return point.x <= fieldRect.maxX && point.x > textEnd(of: field) + 6
    }

    /// 按在输入框左边那一格（放大镜 / 二级里的「‹」）。
    private func isLeftOfField(_ point: NSPoint) -> Bool {
        guard let field = fieldHandle.field else { return false }
        return point.x < field.convert(field.bounds, to: nil).minX
    }

    /// 输入框里文字（含组字中的）末尾的 x，窗口坐标。没字时就是输入框左边。
    private func textEnd(of field: NSTextField) -> CGFloat {
        guard let editor = field.currentEditor() as? NSTextView,
              let layout = editor.layoutManager, let container = editor.textContainer else {
            return field.convert(field.bounds, to: nil).minX
        }
        let used = layout.usedRect(for: container)
        return editor.convert(NSPoint(x: used.maxX + editor.textContainerOrigin.x, y: 0), to: nil).x
    }

    /// 跟着鼠标拖面板，直到松手。返回是不是真的拖了（没过 3pt 算单击）。
    ///
    /// 面板中线靠近基准的水平中线、顶边靠近默认高度时吸过去：画辅助线 + 触控板轻震一下
    /// （照 Raycast）。两条都对上就是默认位置，所以「拖回辅助线」就是恢复默认，不另设按钮。
    /// 松手记下相对默认位置的偏移，下次打开照用（浏览器内按浏览器窗口、跨浏览器按屏幕算）。
    private func trackDrag() -> Bool {
        guard let panel else { return false }
        let start = NSEvent.mouseLocation
        let startFrame = panel.frame
        let centeredX = anchorFrame.midX - startFrame.width / 2
        var moved = false
        var snappedX = false
        var snappedY = false
        while let event = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]),
              event.type == .leftMouseDragged {
            let now = NSEvent.mouseLocation
            let dx = now.x - start.x, dy = now.y - start.y
            if !moved, hypot(dx, dy) < 3 { continue }
            moved = true
            var x = startFrame.minX + dx
            var top = startFrame.maxY + dy
            let snapX = abs(x - centeredX) <= kSearchSnapDistance
            let snapY = abs(top - defaultTopY) <= kSearchSnapDistance
            if snapX { x = centeredX }
            if snapY { top = defaultTopY }
            if (snapX && !snappedX) || (snapY && !snappedY) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            snappedX = snapX
            snappedY = snapY
            panel.setFrameOrigin(NSPoint(x: x, y: top - startFrame.height))
            guides.show(verticalX: snapX ? anchorFrame.midX : nil,
                        horizontalY: snapY ? defaultTopY : nil,
                        in: anchorFrame, below: panel)
        }
        guides.hide()
        guard moved else { return false }
        topY = panel.frame.maxY
        if let screen = panel.screen { visibleFrame = screen.visibleFrame }
        Self.savedOffset = CGSize(width: snappedX ? 0 : panel.frame.midX - anchorFrame.midX,
                                  height: snappedY ? 0 : panel.frame.maxY - defaultTopY)
        return true
    }

    /// 用户拖出来的位置：相对默认位置（基准水平居中、顶边在默认高度）的偏移。没拖过是 0。
    private static var savedOffset: CGSize {
        get {
            guard let pair = UserDefaults.standard.array(forKey: "searchPanelOffset") as? [Double],
                  pair.count == 2, pair.allSatisfy(\.isFinite) else { return .zero }
            return CGSize(width: pair[0], height: pair[1])
        }
        set {
            if newValue == .zero {
                UserDefaults.standard.removeObject(forKey: "searchPanelOffset")
            } else {
                UserDefaults.standard.set([Double(newValue.width), Double(newValue.height)], forKey: "searchPanelOffset")
            }
        }
    }

    private func frame(for size: NSSize, midX: CGFloat) -> NSRect {
        var frame = NSRect(x: midX - size.width / 2, y: topY - size.height,
                           width: size.width, height: size.height)
        if frame.maxX > visibleFrame.maxX { frame.origin.x = visibleFrame.maxX - frame.width }
        if frame.minX < visibleFrame.minX { frame.origin.x = visibleFrame.minX }
        if frame.maxY > visibleFrame.maxY { frame.origin.y = visibleFrame.maxY - frame.height }
        if frame.minY < visibleFrame.minY { frame.origin.y = visibleFrame.minY }
        return frame
    }
}
