# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## プロジェクト概要

playheavy は macOS Accessibility API を使い、任意の GUI アプリの UI 要素を探索・操作・検証する Zig ライブラリ兼 CLI ツール。

## ビルド・テストコマンド

justfile にまとめてある:

```bash
just build          # ライブラリ + CLI をビルド
just test           # 全ユニットテスト実行
just run <pid>      # CLI 実行 (テキストダンプ)
just dylib          # Python バインディング用 .dylib ビルド
just counter-app    # Counter App (Swift + Inspector) 起動
just test-counter   # Counter App E2E テスト
just fmt            # zig fmt 実行
just fmt-check      # フォーマットチェック
just clean          # キャッシュ・出力クリア
```

Zig 0.15.2 を使用。Nix 環境では `nix develop` で Zig + ZLS が利用可能。

## アーキテクチャ

2つのビルドターゲットがある:
- **ライブラリ** (`src/root.zig`) — パブリック API エントリポイント。外部から `ax`, `json`, `screenshot`, `query`, `app` モジュールを利用可能
- **CLI** (`src/main.zig`) — PID を受け取り、テキストダンプまたは codegen を実行
- **Python バインディング** (`python/playheavy/`) — ctypes FFI でライブラリを呼び出す Python ラッパー

### モジュール構成

- `src/ax/bindings.zig` — macOS フレームワークの手書き extern 宣言 (@cImport は使わない)
- `src/ax/element.zig` — `AXUIElementRef` のラッパー。属性取得・アクション実行・子要素列挙
- `src/ax/cf.zig` — CoreFoundation ユーティリティ (CFString ↔ Zig slice 変換、retain/release)
- `src/ax/errors.zig` — AXError (i32) → Zig error 変換
- `src/json.zig` — Element ツリーの JSON ストリーミング出力 (DOM 構築しない)
- `src/screenshot.zig` — CGWindowListCreateImage でキャプチャ → ImageIO で PNG → Base64 ストリーミング出力。PID → WindowID 検索 (CGWindowListCopyWindowInfo) にも対応
- `src/query.zig` — E2E テスト DSL (findElement, findAll, assert*, click, focus, raise, setValue)
- `src/keyboard.zig` — キーボードイベント送信 (press, hotkey, typeText)
- `src/app.zig` — 高レベル App API (auto-wait、Selector ベース操作)
- `src/capi.zig` — C ABI エクスポート (Python バインディング用)
- `src/protocol.zig` — Inspector プロトコル (JSON-RPC 2.0 over TCP)
- `src/inspector.zig` — Inspector SDK サーバー (テスト対象アプリに組み込む)
- `python/playheavy/trace.py` — テストレポート HTML 生成 (複数テストケース・スクリーンショット対応)

### リンクするフレームワーク

ApplicationServices, CoreFoundation, ImageIO の3つ。`link_libc = true`。

## 重要な設計パターン

**CF メモリ管理**: CF/AX オブジェクトは CFRetain/CFRelease で参照カウント管理。`cf.release()`/`cf.retain()` ラッパーを使う。`CFArrayGetValueAtIndex` は非保持参照を返すため、保持する場合は CFRetain が必要。

**Writer インターフェース**: `*std.Io.Writer` をポリモーフィックに使用。テストでは `std.Io.Writer.Allocating` でメモリ上の Writer を生成する。

**extern 宣言方式**: @cImport ではなく `pub extern fn` で手書き宣言。新しい macOS API を追加する場合は `src/ax/bindings.zig` に追記する。

## macOS 権限

- **Accessibility**: `AXIsProcessTrusted()` — System Settings > Privacy & Security > Accessibility
- **Screen Recording**: `CGPreflightScreenCaptureAccess()` — System Settings > Privacy & Security > Screen Recording

## 言語

日本語で返答すること。コード内のコメント・docstring も日本語で記述する。
