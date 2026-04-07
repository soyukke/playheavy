# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## プロジェクト概要

playheavy は macOS Accessibility API を使い、任意の GUI アプリの UI 要素を探索・操作・検証する Zig ライブラリ兼 CLI ツール。Python バインディングと Inspector プロトコル (JSON-RPC 2.0 over TCP) による E2E テスト基盤を提供する。

## ビルド・テストコマンド

justfile にまとめてある:

```bash
just build          # ライブラリ + CLI をビルド
just test           # 全ユニットテスト実行
just fmt            # zig fmt 実行
just fmt-check      # フォーマットチェック
just clean          # キャッシュ・出力クリア

# CLI
just run <pid>      # テキストダンプ
just codegen <pid>  # 操作記録 → Zig テストコード生成

# Python バインディング
just dylib          # .dylib ビルド
just py-example     # Python example 実行

# Inspector / E2E テスト
just counter-app    # Counter App (Swift + Inspector) 起動
just test-counter   # Counter App E2E テスト
just showcase-app   # Showcase App 起動 (全機能テスト用)
just test-showcase  # Showcase App E2E テスト + HTML レポート
just jsonrpc-server # JSON-RPC 2.0 検証テストサーバー起動
just test-jsonrpc   # JSON-RPC 2.0 検証テスト実行
```

単一テスト実行: `pytest examples/test_counter.py --ph-port 9274`

Zig 0.15.2 を使用。Nix 環境では `nix develop` で Zig + ZLS が利用可能。

## アーキテクチャ

3つのビルドターゲット:
- **ライブラリ** (`src/root.zig`) — パブリック API エントリポイント
- **CLI** (`src/main.zig`) — PID を受け取り、テキストダンプまたは codegen を実行
- **共有ライブラリ** (`src/capi.zig`) — C ABI エクスポート。Python バインディング (`python/playheavy/`) が ctypes FFI で呼び出す

### モジュール構成

**Accessibility 層** (`src/ax/`):
- `bindings.zig` — macOS フレームワークの手書き extern 宣言 (@cImport は使わない)
- `element.zig` — `AXUIElementRef` のラッパー。属性取得・アクション実行・子要素列挙
- `cf.zig` — CoreFoundation ユーティリティ (CFString ↔ Zig slice 変換、retain/release)
- `errors.zig` — AXError (i32) → Zig error 変換
- `objc.zig` — Objective-C runtime バインディング (Vision Framework 用 NSArray、msgSend、動的クラス生成)

**機能モジュール**:
- `json.zig` — Element ツリーの JSON ストリーミング出力 (DOM 構築しない)
- `screenshot.zig` — CGWindowListCreateImage でキャプチャ → ImageIO で PNG → Base64 ストリーミング出力
- `ocr.zig` — Vision Framework テキスト認識 (VNRecognizeTextRequest、日本語+英語対応)
- `mouse.zig` — 座標ベース CGEvent クリック (clickAt, doubleClickAt)
- `keyboard.zig` — キーボードイベント送信 (press, hotkey, typeText)
- `image_compare.zig` — ピクセルレベルスクリーンショット差分比較 + ヒートマップ生成
- `wait.zig` — ポーリング戦略 (条件関数、テキスト/要素待機、安定領域検知)
- `query.zig` — E2E テスト DSL (findElement, findAll, assert*, click, focus, raise, setValue)
- `app.zig` — 高レベル App API (auto-wait、Selector ベース操作、40+ パブリックメソッド)
- `codegen.zig` — Playwright スタイルのテスト記録 → Zig コード生成
- `codegen_window.zig` — codegen 用ネイティブ UI ウィンドウ

**Inspector プロトコル**:
- `protocol.zig` — JSON-RPC 2.0 プロトコル定義 (ロール、要素情報、エラーコード、メッセージパース)
- `inspector.zig` — Inspector SDK サーバー (テスト対象アプリに組み込む)
- `inspector_client.zig` — Inspector プロトコルクライアント (テスト側)
- `docs/protocol.md` — プロトコル仕様書 (TCP 9274、12 メソッド、エラーコード、イベント通知)

**Python バインディング** (`python/playheavy/`):
- `__init__.py` — ctypes FFI ラッパー (`App`, `Locator` クラス、30+ C API 関数定義)。`PLAYHEAVY_LIB` 環境変数でライブラリパス指定可能
- `pytest_plugin.py` — pytest プラグイン (--ph-trace, --ph-pid, --ph-app, --ph-port オプション、失敗時自動スクリーンショット)
- `trace.py` — テストレポート HTML 生成 (ステップ追跡、Base64 インライン PNG)

### リンクするフレームワーク

ApplicationServices, CoreFoundation, ImageIO, Vision, AppKit の5つ + objc system library。`link_libc = true`。

## E2E テストパターン

E2E テストは Swift ターゲットアプリ + Inspector SDK + Python pytest の構成:
1. Swift アプリ (`examples/*.swift`) に Inspector SDK を組み込み、TCP 9274 でサーバー起動
2. Python テスト (`examples/test_*.py`) が Inspector プロトコル経由でアプリを操作・検証
3. `--ph-trace=/tmp/trace.html` で HTML レポート出力、テスト失敗時は自動スクリーンショット

## 重要な設計パターン

**CF メモリ管理**: CF/AX オブジェクトは CFRetain/CFRelease で参照カウント管理。`cf.release()`/`cf.retain()` ラッパーを使う。`CFArrayGetValueAtIndex` は非保持参照を返すため、保持する場合は CFRetain が必要。

**Writer インターフェース**: `*std.Io.Writer` をポリモーフィックに使用。テストでは `std.Io.Writer.Allocating` でメモリ上の Writer を生成する。

**extern 宣言方式**: @cImport ではなく `pub extern fn` で手書き宣言。新しい macOS API を追加する場合は `src/ax/bindings.zig` に追記する。ObjC runtime 呼び出しは `src/ax/objc.zig` 経由。

## macOS 権限

- **Accessibility**: `AXIsProcessTrusted()` — System Settings > Privacy & Security > Accessibility
- **Screen Recording**: `CGPreflightScreenCaptureAccess()` — System Settings > Privacy & Security > Screen Recording

## 言語

日本語で返答すること。コード内のコメント・docstring も日本語で記述する。
