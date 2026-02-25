// Counter App — playheavy Inspector プロトコル対応ネイティブアプリ example
//
// シンプルなカウンターアプリに Inspector プロトコルサーバーを組み込み、
// playheavy から E2E テストできるようにする。
//
// 使い方:
//   # 1. ビルド & 起動
//   just counter-app
//
//   # 2. テスト実行 (別ターミナル)
//   just test-counter

import Cocoa

// ================================================================
// Inspector Protocol Server
// ================================================================

class InspectorServer {
    struct Element {
        let name: String
        let role: String
        var text: String
        var bounds: CGRect
        var action: (() -> Void)?
    }

    private var elements: [Element] = []
    private let lock = NSLock()
    private var serverFd: Int32 = -1
    private let port: UInt16
    weak var captureWindow: NSWindow?

    init(port: UInt16 = 9274) {
        self.port = port
    }

    @discardableResult
    func register(
        name: String, role: String, bounds: CGRect = .zero,
        text: String = "", action: (() -> Void)? = nil
    ) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let eid = elements.count
        elements.append(Element(
            name: name, role: role, text: text,
            bounds: bounds, action: action))
        return eid
    }

    func updateText(_ eid: Int, _ text: String) {
        lock.lock()
        defer { lock.unlock() }
        guard eid < elements.count else { return }
        elements[eid].text = text
    }

    func start() {
        Thread.detachNewThread { [weak self] in
            self?.runServer()
        }
    }

    // ----------------------------------------------------------------
    // TCP サーバー
    // ----------------------------------------------------------------

    private func runServer() {
        serverFd = socket(AF_INET, SOCK_STREAM, 0)
        guard serverFd >= 0 else { print("socket() failed"); return }

        var opt: Int32 = 1
        setsockopt(serverFd, SOL_SOCKET, SO_REUSEADDR, &opt,
                   socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian

        let bindOk = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                Darwin.bind(serverFd, p, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOk == 0 else { print("bind() failed: \(errno)"); return }
        guard Darwin.listen(serverFd, 5) == 0 else { print("listen() failed"); return }

        print("Inspector サーバー起動: port \(port)")

        while true {
            let clientFd = Darwin.accept(serverFd, nil, nil)
            if clientFd < 0 { break }
            print("クライアント接続")
            handleConnection(clientFd)
            Darwin.close(clientFd)
            print("クライアント切断")
        }
    }

    private func handleConnection(_ fd: Int32) {
        while true {
            guard let line = readLine(fd) else { return }
            let response = processRequest(line)
            writeLine(fd, response)
        }
    }

    private func readLine(_ fd: Int32) -> String? {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while true {
            let n = Darwin.read(fd, &byte, 1)
            if n <= 0 { return nil }
            if byte == 0x0A { break }
            bytes.append(byte)
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    private func writeLine(_ fd: Int32, _ text: String) {
        var msg = text + "\n"
        msg.withUTF8 { buf in
            guard let base = buf.baseAddress else { return }
            var total = 0
            while total < buf.count {
                let n = Darwin.write(fd, base + total, buf.count - total)
                if n <= 0 { break }
                total += n
            }
        }
    }

    // ----------------------------------------------------------------
    // リクエスト処理
    // ----------------------------------------------------------------

    private func processRequest(_ line: String) -> String {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? Int,
              let method = json["method"] as? String
        else {
            return "{\"id\":0,\"error\":\"invalid request\"}"
        }

        switch method {
        case "ping":
            return "{\"id\":\(id),\"ok\":true}"
        case "list":
            return handleList(id: id)
        case "find":
            return handleFind(id: id, role: json["role"] as? String,
                              name: json["name"] as? String)
        case "click":
            return handleClick(id: id, eid: json["eid"] as? Int ?? -1)
        case "get_text":
            return handleGetText(id: id, eid: json["eid"] as? Int ?? -1)
        case "screenshot":
            return handleScreenshot(id: id)
        default:
            return "{\"id\":\(id),\"error\":\"unknown method\"}"
        }
    }

    private func handleList(id: Int) -> String {
        lock.lock()
        defer { lock.unlock() }

        let elems = elements.enumerated().map { eid, elem in
            let b = elem.bounds
            return "{\"eid\":\(eid),\"role\":\"\(elem.role)\",\"name\":\"\(elem.name)\","
                + "\"x\":\(b.origin.x),\"y\":\(b.origin.y),"
                + "\"w\":\(b.size.width),\"h\":\(b.size.height),"
                + "\"text\":\"\(elem.text)\"}"
        }
        return "{\"id\":\(id),\"elements\":[\(elems.joined(separator: ","))]}"
    }

    private func handleFind(id: Int, role: String?, name: String?) -> String {
        lock.lock()
        defer { lock.unlock() }

        for (eid, elem) in elements.enumerated() {
            if let r = role, elem.role != r { continue }
            if let n = name, elem.name != n { continue }
            let b = elem.bounds
            return "{\"id\":\(id),\"eid\":\(eid),\"role\":\"\(elem.role)\","
                + "\"name\":\"\(elem.name)\","
                + "\"x\":\(b.origin.x),\"y\":\(b.origin.y),"
                + "\"w\":\(b.size.width),\"h\":\(b.size.height),"
                + "\"text\":\"\(elem.text)\"}"
        }
        return "{\"id\":\(id),\"error\":\"not found\"}"
    }

    private func handleClick(id: Int, eid: Int) -> String {
        lock.lock()
        guard eid >= 0, eid < elements.count else {
            lock.unlock()
            return "{\"id\":\(id),\"error\":\"invalid eid\"}"
        }
        let elem = elements[eid]
        let action = elem.action
        let cx = elem.bounds.origin.x + elem.bounds.size.width / 2
        let cy = elem.bounds.origin.y + elem.bounds.size.height / 2
        lock.unlock()

        // コールバックをメインスレッドで実行
        if let action = action {
            DispatchQueue.main.sync {
                action()
            }
        }

        return "{\"id\":\(id),\"ok\":true,\"x\":\(cx),\"y\":\(cy)}"
    }

    private func handleGetText(id: Int, eid: Int) -> String {
        lock.lock()
        defer { lock.unlock() }

        guard eid >= 0, eid < elements.count else {
            return "{\"id\":\(id),\"error\":\"invalid eid\"}"
        }
        return "{\"id\":\(id),\"text\":\"\(elements[eid].text)\"}"
    }

    private func handleScreenshot(id: Int) -> String {
        var base64 = ""
        DispatchQueue.main.sync {
            guard let window = self.captureWindow,
                  let view = window.contentView else { return }
            let bounds = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
            view.cacheDisplay(in: bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            base64 = png.base64EncodedString()
        }
        if base64.isEmpty {
            return "{\"id\":\(id),\"error\":\"capture failed\"}"
        }
        return "{\"id\":\(id),\"image\":\"\(base64)\"}"
    }
}

// ================================================================
// Counter App
// ================================================================

class CounterAppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var counterLabel: NSTextField!
    var count = 0
    let server = InspectorServer()
    var counterEid = -1

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupWindow()
        setupInspector()
        server.captureWindow = window
        server.start()
    }

    func setupWindow() {
        let rect = NSRect(x: 0, y: 0, width: 300, height: 200)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Counter App"
        window.isReleasedWhenClosed = false

        let contentView = window.contentView!

        // カウンター表示
        counterLabel = NSTextField(labelWithString: "0")
        counterLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 48, weight: .medium)
        counterLabel.alignment = .center
        counterLabel.frame = NSRect(x: 50, y: 100, width: 200, height: 60)
        contentView.addSubview(counterLabel)

        // - ボタン
        let minusBtn = NSButton(title: "−", target: self, action: #selector(decrement))
        minusBtn.frame = NSRect(x: 30, y: 30, width: 80, height: 40)
        minusBtn.bezelStyle = .rounded
        contentView.addSubview(minusBtn)

        // Reset ボタン
        let resetBtn = NSButton(title: "Reset", target: self, action: #selector(reset))
        resetBtn.frame = NSRect(x: 110, y: 30, width: 80, height: 40)
        resetBtn.bezelStyle = .rounded
        contentView.addSubview(resetBtn)

        // + ボタン
        let plusBtn = NSButton(title: "+", target: self, action: #selector(increment))
        plusBtn.frame = NSRect(x: 190, y: 30, width: 80, height: 40)
        plusBtn.bezelStyle = .rounded
        contentView.addSubview(plusBtn)

        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func setupInspector() {
        counterEid = server.register(name: "Counter", role: "text", text: "0")

        server.register(name: "+", role: "button") { [weak self] in
            self?.increment()
        }

        server.register(name: "-", role: "button") { [weak self] in
            self?.decrement()
        }

        server.register(name: "Reset", role: "button") { [weak self] in
            self?.reset()
        }
    }

    @objc func increment() {
        count += 1
        updateDisplay()
    }

    @objc func decrement() {
        count -= 1
        updateDisplay()
    }

    @objc func reset() {
        count = 0
        updateDisplay()
    }

    func updateDisplay() {
        counterLabel.stringValue = "\(count)"
        server.updateText(counterEid, "\(count)")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}

// ================================================================
// Main
// ================================================================

let app = NSApplication.shared
let delegate = CounterAppDelegate()
app.delegate = delegate
app.run()
