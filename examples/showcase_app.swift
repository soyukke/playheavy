// Showcase App — playheavy 全機能テスト用ネイティブアプリ
//
// keyboard, scroll, element state, expect, fill, click 全てをテスト可能な
// 標準的な Cocoa ウィジェットを配置したアプリ。
//
// 使い方:
//   # 1. ビルド & 起動
//   just showcase-app
//
//   # 2. テスト実行 (別ターミナル)
//   just test-showcase

import Cocoa

class ShowcaseAppDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    var window: NSWindow!
    var inputField: NSTextField!      // AXTextField — キーボード入力・fill テスト
    var outputLabel: NSTextField!     // AXStaticText — expect_text テスト
    var clearButton: NSButton!        // AXButton — click テスト
    var submitButton: NSButton!       // AXButton — is_enabled テスト
    var toggleCheckbox: NSButton!     // AXCheckBox — is_checked テスト
    var statusLabel: NSTextField!     // AXStaticText — 状態表示
    var scrollView: NSScrollView!     // AXScrollArea — scroll テスト

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupWindow()
    }

    func setupWindow() {
        let rect = NSRect(x: 0, y: 0, width: 420, height: 500)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Showcase App"
        window.isReleasedWhenClosed = false

        let contentView = window.contentView!
        var y: CGFloat = 440

        // --- Input セクション ---
        let inputLabel = NSTextField(labelWithString: "Input:")
        inputLabel.frame = NSRect(x: 20, y: y, width: 55, height: 20)
        contentView.addSubview(inputLabel)

        inputField = NSTextField(frame: NSRect(x: 80, y: y - 2, width: 230, height: 24))
        inputField.placeholderString = "テキストを入力..."
        inputField.setAccessibilityTitle("Input")
        inputField.delegate = self
        contentView.addSubview(inputField)

        clearButton = NSButton(title: "Clear", target: self, action: #selector(clearInput))
        clearButton.frame = NSRect(x: 320, y: y - 4, width: 80, height: 30)
        clearButton.bezelStyle = .rounded
        contentView.addSubview(clearButton)

        y -= 50

        // --- チェックボックス + Submit ---
        toggleCheckbox = NSButton(checkboxWithTitle: "Enable Submit", target: self, action: #selector(toggleSubmit))
        toggleCheckbox.frame = NSRect(x: 20, y: y, width: 160, height: 24)
        toggleCheckbox.state = .on
        contentView.addSubview(toggleCheckbox)

        submitButton = NSButton(title: "Submit", target: self, action: #selector(submitText))
        submitButton.frame = NSRect(x: 200, y: y - 2, width: 90, height: 30)
        submitButton.bezelStyle = .rounded
        contentView.addSubview(submitButton)

        y -= 50

        // --- Output ---
        let outputTitleLabel = NSTextField(labelWithString: "Output:")
        outputTitleLabel.frame = NSRect(x: 20, y: y, width: 55, height: 20)
        contentView.addSubview(outputTitleLabel)

        outputLabel = NSTextField(labelWithString: "")
        outputLabel.frame = NSRect(x: 80, y: y, width: 320, height: 20)
        outputLabel.setAccessibilityTitle("Output")
        contentView.addSubview(outputLabel)

        y -= 40

        // --- Status ---
        statusLabel = NSTextField(labelWithString: "Ready")
        statusLabel.frame = NSRect(x: 20, y: y, width: 380, height: 20)
        statusLabel.setAccessibilityTitle("Status")
        contentView.addSubview(statusLabel)

        y -= 30

        // --- スクロールエリア ---
        scrollView = NSScrollView(frame: NSRect(x: 20, y: 20, width: 380, height: y - 30))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.autoresizingMask = [.width, .height]

        let clipBounds = scrollView.contentView.bounds
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: clipBounds.width, height: 1200))
        textView.isEditable = false
        textView.isSelectable = true
        textView.autoresizingMask = [.width]

        var lines: [String] = []
        for i in 1...50 {
            lines.append("Item \(i): サンプルテキスト — スクロールテスト用コンテンツ")
        }
        textView.string = lines.joined(separator: "\n")

        scrollView.documentView = textView
        contentView.addSubview(scrollView)

        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func clearInput() {
        inputField.stringValue = ""
        statusLabel.stringValue = "Cleared"
    }

    @objc func submitText() {
        outputLabel.stringValue = inputField.stringValue
        statusLabel.stringValue = "Submitted: \(inputField.stringValue)"
    }

    @objc func toggleSubmit() {
        submitButton.isEnabled = (toggleCheckbox.state == .on)
        statusLabel.stringValue = submitButton.isEnabled ? "Submit enabled" : "Submit disabled"
    }

    func controlTextDidChange(_ notification: Notification) {
        statusLabel.stringValue = "Typing: \(inputField.stringValue)"
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}

// ================================================================
// Main
// ================================================================

let app = NSApplication.shared
let delegate = ShowcaseAppDelegate()
app.delegate = delegate
app.run()
