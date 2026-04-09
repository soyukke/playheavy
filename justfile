# playheavy - macOS Accessibility E2E テストライブラリ

# ビルド
build:
    zig build

# ユニットテスト実行
test:
    zig build test

# CLI 実行 (例: just run $(pgrep Calculator))
run pid *args:
    zig build run -- {{pid}} {{args}}

# フォーマット
fmt:
    zig fmt src/

# フォーマットチェック
fmt-check:
    zig fmt --check src/

# 座標ベースマウスクリック手動テスト (例: just test-mouse $(pgrep Calculator))
test-mouse pid:
    zig build run -- {{pid}} --test-mouse

# OCR テスト (例: just test-ocr $(pgrep Calculator))
test-ocr pid:
    zig build run -- {{pid}} --test-ocr

# Codegen: 操作記録 → Zig テストコード生成 (例: just codegen $(pgrep Calculator))
codegen pid *args:
    zig build run -- {{pid}} --codegen {{args}}

# 共有ライブラリ (.dylib) ビルド — Python バインディング用
dylib:
    zig build dylib

# Python example 実行 (例: just py-example)
py-example:
    PYTHONPATH=python python examples/test_calculator.py

# Zig 高レベル API example 実行 (例: just zig-example $(pgrep Calculator))
zig-example pid:
    zig build example-app -- {{pid}}

# Inspector SDK デモ (ゲーム側サーバー起動)
inspector:
    zig build example-inspector

# Inspector テスト (Python からプロトコル経由でテスト)
inspector-test:
    PYTHONPATH=python python examples/test_inspector.py

# Counter App ビルド & 起動 (Swift + Inspector プロトコル)
counter-app:
    mkdir -p zig-out/bin
    swiftc -o zig-out/bin/counter_app examples/counter_app.swift -framework Cocoa
    zig-out/bin/counter_app

# Counter App テスト (Python から Inspector プロトコル経由)
test-counter:
    PYTHONPATH=python python examples/test_counter.py

# Showcase App ビルド & 起動 (playheavy 全機能テスト用)
showcase-app:
    mkdir -p zig-out/bin
    swiftc -o zig-out/bin/showcase_app examples/showcase_app.swift -framework Cocoa
    zig-out/bin/showcase_app

# Showcase App テスト (全機能 E2E テスト + HTML レポート)
test-showcase:
    zig build dylib
    mkdir -p zig-out/bin
    swiftc -o zig-out/bin/showcase_app examples/showcase_app.swift -framework Cocoa
    PYTHONPATH=python python examples/test_showcase.py

# JSON-RPC 2.0 検証テストサーバー起動
jsonrpc-server:
    zig build example-jsonrpc-test

# JSON-RPC 2.0 検証テスト実行
test-jsonrpc:
    PYTHONPATH=python python examples/test_jsonrpc.py

# 開発環境セットアップ (clone 後に1回実行)
setup:
    cp scripts/hooks/pre-commit .git/hooks/pre-commit
    chmod +x .git/hooks/pre-commit
    @echo "✓ git hooks をインストールしました"

# キャッシュ・出力クリア
clean:
    rm -rf .zig-cache zig-out
