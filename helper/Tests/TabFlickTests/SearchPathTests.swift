import Foundation
import Testing
@testable import tabflick

@MainActor
struct SearchPathTests {
    @Test func selectionUsesOnlyInjectedMemory() async {
        // shared 首次访问就绑定磁盘文件。用独立进程和临时家目录，回归时也不会写用户的记忆。
        await #expect(processExitsWith: .success) {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: home) }
            setenv("CFFIXED_USER_HOME", home.path, 1)
            try #require(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
                         == home.resolvingSymlinksInPath().path)
            try await MainActor.run {
                let panel = TabSearchPanel()
                let model = panel.model
                var picked: String?
                panel.pickHandler = { if case .url(let url, _) = $0 { picked = url } }
                model.query = "example.org"
                let identity = try #require(model.selectedRow?.memoryIdentity)
                try #require(model.memory == nil)
                model.submit()
                try #require(picked == identity)
                try #require(SearchMemory.shared.table.isEmpty)

                let memory = SearchMemory(file: nil)
                model.memory = memory
                model.quickPick(0)
                try #require(memory.table["example.org"]?[identity]?.count == 1)
                try #require(SearchMemory.shared.table.isEmpty)
            }
        }
    }

    @Test(arguments: ["~", "~/", #"\~/"#])
    func home(_ input: String) async {
        let model = TabSearchModel()
        model.query = input
        await model.pathTask?.value
        #expect(model.selectedRow?.filePath == NSHomeDirectory())
    }

    @Test func pastedFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("报告 1 #2.txt")
        try Data().write(to: file)
        let model = TabSearchModel()
        model.searchBrowser = "test"
        for input in [file.path, "\"\(file.path)\"", "'\(file.path)'", file.absoluteString,
                      file.path.replacingOccurrences(of: " ", with: #"\ "#)] {
            model.query = input
            await model.pathTask?.value
            #expect(model.selectedRow?.filePath == file.path)
            #expect(model.selectedRow?.displayTitle == file.lastPathComponent)
            #expect(model.sectionKind(at: 0) == .top)
            #expect(model.selectedRow?.memoryIdentity == nil)
        }
        #expect(model.showActions())
        guard case .command(.revealInFinder, let target) = model.rows[1] else {
            Issue.record("Missing Show in Finder action")
            return
        }
        #expect(target.filePath == file.path)
        #expect(model.escape())
        #expect(model.selectedRow?.filePath == file.path)
        try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("renamed.txt"))
        model.query = ""
        model.query = file.path
        await model.pathTask?.value
        #expect(model.selectedRow?.filePath == nil)
    }

    @Test(arguments: [false, true])
    func immediateReturn(global: Bool) async {
        let model = TabSearchModel()
        model.isGlobal = global
        model.searchBrowser = "test"
        var picks: [String] = []
        model.onPick = { picks.append($0.filePath ?? "web") }
        model.query = "/"
        model.submit()
        model.query = "~/"
        model.submit()
        await model.pathTask?.value
        #expect(picks == [NSHomeDirectory()])
        model.query = "/"
        model.quickPick(0)
        await model.pathTask?.value
        #expect(picks == [NSHomeDirectory(), "/"])
    }

    @Test func actionsAndRestoration() async throws {
        let model = TabSearchModel()
        model.query = #"\~/"#
        model.showActions()
        await model.pathTask?.value
        #expect(model.actionTarget?.filePath == NSHomeDirectory())
        model.move(1)
        let state = try #require(model.subState)
        let reopened = TabSearchModel()
        reopened.query = model.baseQuery
        reopened.restore(state)
        await reopened.pathTask?.value
        #expect(reopened.actionTarget?.filePath == NSHomeDirectory())
        #expect(reopened.cursor == 1)
    }

    @Test func invalidAndNonPaths() async {
        let model = TabSearchModel()
        model.searchBrowser = "test"
        model.query = "/\(UUID().uuidString)"
        await model.pathTask?.value
        guard case .action(.webSearch) = model.selectedRow else {
            Issue.record("Missing path should leave search results intact")
            return
        }
        for input in ["example.org/a", "https://example.org/", "1/2", "abc", "file://host/a"] {
            model.query = input
            #expect(model.pathTask == nil)
        }
    }

    @Test func panelRoutes() async throws {
        // 不显示窗口，只接住面板发给控制器的打开和定位动作。
        let panel = TabSearchPanel()
        let model = panel.model
        var opened: [URL] = []
        var revealed: [String] = []
        panel.pickHandler = { if case .file(let url) = $0 { opened.append(url) } }
        panel.commandHandler = { command, row in
            if command == .revealInFinder, let path = row.filePath { revealed.append(path) }
        }
        let file = URL(fileURLWithPath: #filePath)
        model.query = file.path
        await model.pathTask?.value
        let row = try #require(model.selectedRow)
        model.onPick?(row)
        model.setCursor(0, source: .mouse)
        #expect(model.showActions())
        model.quickPick(1)
        #expect(revealed == [file.path])
        model.leaveActions()
        model.query = "~/"
        model.submit()
        await model.pathTask?.value
        #expect(opened.map(\.path) == [file.path, NSHomeDirectory()])
        #expect(opened.map(\.hasDirectoryPath) == [false, true])
    }

    @Test func recentFileStillUsesDefaultApp() {
        let panel = TabSearchPanel()
        let file = RecentFile(path: #filePath, name: "SearchPathTests.swift",
                              contentType: "public.swift-source", lastUsed: Date())
        var opened: URL?
        panel.pickHandler = { if case .file(let url) = $0 { opened = url } }
        panel.model.onRecentFilesChange = nil
        panel.model.showRecentFiles(cached: [file])
        panel.model.submit()
        #expect(opened?.path == file.path)
    }

    @Test func quickPickAfterCursorMovement() async {
        let model = TabSearchModel()
        model.searchBrowser = "test"
        var picks: [String] = []
        model.onPick = { picks.append($0.filePath ?? "web") }
        model.query = "~/"
        model.setCursor(0, source: .mouse)
        model.quickPick(0)
        await model.pathTask?.value
        #expect(picks == [NSHomeDirectory()])
    }

    @Test func modeSwitchAndDismissal() async {
        let model = TabSearchModel()
        model.onPick = { _ in Issue.record("Opened a stale result") }
        model.query = "~/"
        model.submit()
        let old = model.pathTask
        model.select(.folders)
        await old?.value
        #expect(model.rows.isEmpty)
        model.select(.all)
        await model.pathTask?.value
        #expect(model.selectedRow?.filePath == NSHomeDirectory())
        model.query = "/"
        model.submit()
        let pending = model.pathTask
        model.cancelPathLookup()
        await pending?.value
    }
}
