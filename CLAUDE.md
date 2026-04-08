# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## プロジェクト概要

playheavy は macOS Accessibility API で GUI アプリの UI 要素を探索・操作・検証する Zig ライブラリ + CLI + Python バインディング。Inspector プロトコル (JSON-RPC 2.0 over TCP) により、AX 非対応のアプリも E2E テスト可能にする。

## ビルド・テスト

```bash
just build          # ライブラリ + CLI をビルド
just test           # 全ユニットテスト実行
just dylib          # Python バインディング用 .dylib ビルド
just fmt            # zig fmt src/
just clean          # キャッシュ・出力クリア
```

E2E テストは対象アプリを先に起動してから実行する:
```bash
just counter-app    # ターミナル1: Counter App 起動 (TCP 9274)
just test-counter   # ターミナル2: Python E2E テスト
just test-showcase  # Showcase App ビルド→起動→テスト→HTML レポート (一括)
```

単一テスト: `pytest examples/test_counter.py --ph-port 9274`

Zig 0.15.2。Nix 環境は `nix develop` で Zig + ZLS が入る。

## アーキテクチャの層構造

```
Python (ctypes FFI)  ←→  C ABI (capi.zig)  ←→  Zig ライブラリ (root.zig)
     │                                              │
pytest_plugin.py                               ax/ (低レベル AX API)
trace.py (HTMLレポート)                        app.zig (高レベル API)
                                               query.zig (E2E DSL)
                                               protocol.zig + inspector.zig (JSON-RPC)
```

- **低レベル**: `ax/element.zig` は `AXUIElementRef` を直接操作。CF メモリ管理が必要
- **高レベル**: `app.zig` は auto-wait + Selector パターンでメモリ管理を隠蔽
- **C ABI**: `capi.zig` が Zig エラーを C エラーコードに変換し、Python から呼び出し可能にする

### 2つの動作モード

| モード | 接続方法 | 用途 |
|--------|----------|------|
| **AX モード** | `App(pid=...)` / `App.launch("名前")` | 任意の macOS アプリをそのままテスト |
| **Inspector モード** | `App.connect(port=9274)` | アプリに Inspector SDK を組み込んでテスト (AX 非対応ゲーム等) |

**混在不可**: AX モードと Inspector モードでは使えるメソッドが異なる。Inspector モードでは `waitForText()`, `assertScreenshot()` 等の AX 依存メソッドは動かない。

## 新しい API を Python に公開する手順

4ファイルを必ずセットで変更する:

1. **Zig 実装** (`src/app.zig` 等) — 機能を実装
2. **C ABI** (`src/capi.zig`) — `export fn ph_*` で公開。引数は C 互換型のみ (`c_int`, `[*:0]const u8`, `*anyopaque`)。エラーは `errToCode()` で負の整数に変換して返す
3. **Python ctypes** (`python/playheavy/__init__.py`) — `_lib.ph_*.restype` / `.argtypes` を定義
4. **Python ラッパー** (同ファイル) — `App` or `Locator` クラスにメソッド追加

**エラーコードの罠**: `errToCode()` にマッピングを追加し忘れると `-99` (汎用エラー) が返り、Python 側の例外型が間違う。`errToCode()` と `_ERROR_MAP` は必ず同時に更新する。

## CF メモリ管理 — 間違えるとクラッシュする

macOS CoreFoundation は参照カウント方式。`src/ax/cf.zig` の `retain()`/`release()` を使う。

**ルール 1: "Copy" 関数の戻り値は必ず release**
```zig
const value = try element.copyAttributeValue("AXRole");
defer cf.release(value);  // 忘れるとリーク
```

**ルール 2: CFArray の要素は非保持参照 — 保持するなら retain が必要**
```zig
const child_ref = c.CFArrayGetValueAtIndex(array, i);
cf.retain(child_ref);  // 忘れると array 解放後にクラッシュ
```

**ルール 3: getChildren() は二段階解放**
```zig
const children = try element.getChildren(allocator);
defer {
    for (children) |child| child.deinit();  // 各要素の CFRelease
    allocator.free(children);                // Zig 配列の解放
}
```

**高レベル API (`app.zig`) を使えば自動管理される**。`query.zig` を直接使う場合のみ手動管理が必要。

## Inspector プロトコル

仕様は `docs/protocol.md`。Swift アプリ側の組み込み手順:
1. `InspectorServer` を生成
2. `server.register()` で UI 要素を登録 (eid が返る)
3. `server.start()` で TCP 9274 リスン開始
4. ゲームループ等で `server.updateText(eid, newText)` を呼び状態同期

テスト側は `health` メソッドで `ready=true` を待ってから操作する。待たないと初期化レースが起きる。

## macOS 外部宣言の追加方法

`@cImport` は使わない。新しい macOS API が必要な場合:
- `src/ax/bindings.zig` に `pub extern fn` で宣言を追記
- ObjC runtime 呼び出しは `src/ax/objc.zig` の `objc_msgSend` 経由

## build.zig の注意

新しいビルドターゲットを追加する場合、**フレームワークリンクはモジュール単位で必要**。`lib_mod` にリンクしても他モジュールには伝播しない。5 フレームワーク + objc を全モジュールに設定する。

## macOS 権限

- **Accessibility**: System Settings > Privacy & Security > Accessibility
- **Screen Recording**: System Settings > Privacy & Security > Screen Recording

## 言語

日本語で返答すること。コード内のコメント・docstring も日本語で記述する。
