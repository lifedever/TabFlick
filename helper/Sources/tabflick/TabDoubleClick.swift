import Cocoa

/// 只观察，不拦截。第一下由浏览器选中标签，第二下松开后再核对。
@MainActor
final class TabDoubleClick {
    private var monitor: Any?
    private var first: CGPoint?
    private var generation = 0
    private let queue = DispatchQueue(label: "com.tabflick.tabHitTest")

    typealias HitHandler = (String) -> Void

    func configure(enabled: Bool, prepare: @escaping (String) -> HitHandler?) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        first = nil
        generation += 1
        guard enabled else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self else { return }
            generation += 1
            let previous = first
            first = nil
            guard event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                  let point = event.cgEvent?.location else { return }
            if event.clickCount == 1 { first = point; return }
            guard event.clickCount == 2, let previous,
                  let app = NSWorkspace.shared.frontmostApplication,
                  let browser = app.bundleIdentifier, BrowserSupport.isSupported(browser),
                  let onHit = prepare(browser) else { return }
            let pid = app.processIdentifier
            let token = generation
            let time = event.timestamp
            queue.async {
                guard ProcessInfo.processInfo.systemUptime - time < 0.5,
                      let title = TabHitTest.title(pid: pid, first: previous, second: point) else { return }
                DispatchQueue.main.async {
                    guard token == self.generation, ProcessInfo.processInfo.systemUptime - time < 0.5,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                    onHit(title)
                }
            }
        }
        if monitor == nil { log("Cannot observe tab double-clicks") }
    }
}

enum TabHitTest {
    static func matches(_ label: String, title: String) -> Bool {
        !title.isEmpty && (label == title || label.hasPrefix(title + " "))
    }

    static func title(pid: pid_t, first: CGPoint, second: CGPoint) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let window = ChromeWindowLocator.axElement(app, kAXFocusedWindowAttribute) else { return nil }
        return search(window, depth: 0, inStrip: false, first: first, second: second)
    }

    // Chrome 的位置查询会命中覆盖标签栏的空组。按控件边界找选中标签，
    // 只走窗口的原生容器，不进入网页里的 ARIA tablist。
    private static func search(_ item: AXUIElement, depth: Int, inStrip: Bool,
                               first: CGPoint, second: CGPoint) -> String? {
        guard depth < 20, let role = read(item, kAXRoleAttribute) as? String else { return nil }
        if inStrip && role == "AXRadioButton" {
            guard read(item, kAXSubroleAttribute) as? String == "AXTabButton",
                  (read(item, kAXValueAttribute) as? NSNumber)?.boolValue == true,
                  let frame = bounds(item), frame.contains(first), frame.contains(second) else { return nil }
            for child in children(item) where read(child, kAXRoleAttribute) as? String == "AXButton" {
                if let rect = bounds(child), rect.contains(first) || rect.contains(second) { return nil }
            }
            return read(item, kAXTitleAttribute) as? String
        }
        guard ["AXWindow", "AXGroup", "AXTabGroup", "AXScrollArea", "AXSplitGroup"].contains(role) else { return nil }
        if role == "AXTabGroup", let frame = bounds(item), !frame.contains(second) { return nil }
        for child in children(item) {
            if let title = search(child, depth: depth + 1, inStrip: inStrip || role == "AXTabGroup",
                                  first: first, second: second) { return title }
        }
        return nil
    }

    private static func bounds(_ item: AXUIElement) -> CGRect? {
        guard let point = ChromeWindowLocator.axPoint(item, kAXPositionAttribute),
              let size = ChromeWindowLocator.axSize(item, kAXSizeAttribute) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func children(_ item: AXUIElement) -> [AXUIElement] {
        read(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func read(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(item, key as CFString, &value)
        return value
    }
}
