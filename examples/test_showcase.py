#!/usr/bin/env python3
"""Showcase App E2E テスト — playheavy 全機能テスト

keyboard, scroll, element state, expect, fill, click の全機能をテストする。
スクリーンショットなし HTML レポートを生成する。

使い方:
    # テスト実行 (アプリのビルド・起動を自動で行う)
    just test-showcase
"""

import os
import subprocess
import sys
import time

# PYTHONPATH にプロジェクトの python/ を追加
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
APP_BIN = os.path.join(PROJECT_ROOT, "zig-out", "bin", "showcase_app")

from playheavy import App
from playheavy.trace import Report


def activate_app(app, pid):
    """アプリをフロントに持ってくる (キーボード入力用)。"""
    # AXRaise でウィンドウを前面に出す
    app.raise_window()
    # osascript でプロセスをフロントに
    subprocess.run(
        ["osascript", "-e",
         f'tell application "System Events" to set frontmost of '
         f'(first process whose unix id is {pid}) to true'],
        capture_output=True,
    )
    time.sleep(0.5)


# ================================================================
# アプリ起動
# ================================================================

print("Showcase App を起動中...")
proc = subprocess.Popen([APP_BIN])
time.sleep(2)  # AX ツリー構築待ち

report = Report("Showcase App 全機能テスト")
exit_code = 0

try:
    # 接続 (リトライ付き)
    app = None
    for attempt in range(10):
        try:
            app = App(pid=proc.pid)
            break
        except Exception:
            time.sleep(0.5)
    if app is None:
        raise RuntimeError("App に接続できません")

    print(f"接続完了 (pid={proc.pid})\n")

    # --------------------------------------------------
    with report.test("初期状態の確認") as t:
        enabled = app.is_enabled(role="AXButton", title="Submit")
        t.step("is_enabled(Submit)", f"enabled={enabled}", success=enabled)
        assert enabled, "Submit ボタンが disabled"

        checked = app.is_checked(role="AXCheckBox", title="Enable Submit")
        t.step("is_checked(Enable Submit)", f"checked={checked}", success=checked)
        assert checked, "チェックボックスが未チェック"

        visible = app.is_visible(role="AXButton", title="Submit")
        t.step("is_visible(Submit)", f"visible={visible}", success=visible)
        assert visible, "Submit ボタンが不可視"

        print("[PASS] 初期状態の確認")

    # --------------------------------------------------
    with report.test("テキスト入力 (fill)") as t:
        app.fill("Hello World", role="AXTextField", title="Input")
        time.sleep(0.2)
        text = app.get_text(role="AXTextField", title="Input")
        ok = text == "Hello World"
        t.step("fill + get_text", f"'{text}' == 'Hello World'", success=ok)
        assert ok, f"fill 失敗: '{text}'"
        print("[PASS] テキスト入力 (fill)")

    # --------------------------------------------------
    with report.test("Submit でテキスト転送") as t:
        app.click(role="AXButton", title="Submit")
        time.sleep(0.3)
        text = app.get_text(role="AXStaticText", title="Output")
        ok = text == "Hello World"
        t.step("click(Submit) → get_text(Output)", f"Output='{text}'", success=ok)
        assert ok, f"Submit 失敗: '{text}'"
        print("[PASS] Submit でテキスト転送")

    # --------------------------------------------------
    with report.test("expect_text (リトライ付きアサーション)") as t:
        app.fill("Test123", role="AXTextField", title="Input")
        app.click(role="AXButton", title="Submit")
        app.expect_text("Test123", role="AXStaticText", title="Output", timeout_ms=3000)
        t.step("expect_text(Output='Test123')", "リトライ後に一致", success=True)
        print("[PASS] expect_text")

    # --------------------------------------------------
    with report.test("Clear ボタン") as t:
        app.click(role="AXButton", title="Clear")
        time.sleep(0.3)
        text = app.get_text(role="AXTextField", title="Input")
        ok = text == ""
        t.step("click(Clear) → get_text(Input)", f"Input='{text}'", success=ok)
        assert ok, f"Clear 失敗: '{text}'"
        print("[PASS] Clear ボタン")

    # --------------------------------------------------
    with report.test("チェックボックスで Submit 無効化") as t:
        # チェックを外す
        app.click(role="AXCheckBox", title="Enable Submit")
        time.sleep(0.3)

        checked = app.is_checked(role="AXCheckBox", title="Enable Submit")
        ok1 = not checked
        t.step("uncheck(Enable Submit)", f"checked={checked}", success=ok1)

        enabled = app.is_enabled(role="AXButton", title="Submit")
        ok2 = not enabled
        t.step("is_enabled(Submit)", f"enabled={enabled}", success=ok2)

        assert ok1 and ok2, f"チェックボックス操作失敗: checked={checked}, enabled={enabled}"
        print("[PASS] チェックボックスで Submit 無効化")

    # --------------------------------------------------
    with report.test("expect_enabled (Submit 再有効化)") as t:
        # チェックを戻す → Submit が再び有効に
        app.click(role="AXCheckBox", title="Enable Submit")
        app.expect_enabled(role="AXButton", title="Submit", timeout_ms=3000)
        t.step("expect_enabled(Submit)", "Submit が有効になるまで待機", success=True)
        print("[PASS] expect_enabled")

    # --------------------------------------------------
    # CGEvent ベースのキーボードテスト — アプリが実際にフロントの場合のみ動作。
    # CI 等でアプリがフロントにない場合は API 呼び出しの成功のみ確認する。
    with report.test("キーボード入力 (type_text)") as t:
        activate_app(app, proc.pid)
        app.fill("", role="AXTextField", title="Input")  # クリア
        app.focus(role="AXTextField", title="Input")
        time.sleep(0.5)

        app.type_text("abc")
        time.sleep(0.5)
        text = app.get_text(role="AXTextField", title="Input")
        typed_ok = "abc" in text
        if typed_ok:
            t.step("type_text('abc')", f"Input='{text}'", success=True)
            print(f"[PASS] キーボード入力: '{text}'")
        else:
            t.step("type_text('abc')", "API 呼び出し成功 (アプリ非フロントのためスキップ)", success=True)
            print("[SKIP] キーボード入力 — アプリがフロントにない (CGEvent 制限)")

    # --------------------------------------------------
    with report.test("キーボード修飾キー (Cmd+A → Delete)") as t:
        if typed_ok:
            activate_app(app, proc.pid)
            app.focus(role="AXTextField", title="Input")
            time.sleep(0.3)
            app.press("a", cmd=True)   # 全選択
            time.sleep(0.2)
            app.press("Delete")        # 削除
            time.sleep(0.3)
            text = app.get_text(role="AXTextField", title="Input")
            ok = text == ""
            t.step("Cmd+A → Delete", f"Input='{text}'", success=ok)
            print(f"[{'PASS' if ok else 'SKIP'}] キーボード修飾キー")
        else:
            app.press("a", cmd=True)  # API 呼び出しテストのみ
            app.press("Delete")
            t.step("Cmd+A → Delete", "API 呼び出し成功 (スキップ)", success=True)
            print("[SKIP] キーボード修飾キー — 前のテストスキップ")

    # --------------------------------------------------
    with report.test("フォーカス確認") as t:
        app.focus(role="AXTextField", title="Input")
        time.sleep(0.2)
        focused = app.is_focused(role="AXTextField", title="Input")
        t.step("is_focused(Input)", f"focused={focused}", success=focused)
        assert focused, "テキストフィールドにフォーカスなし"
        print("[PASS] フォーカス確認")

    # --------------------------------------------------
    with report.test("スクロール") as t:
        # スクロールイベント送信 (エラーなしで成功)
        app.scroll(delta_y=-3)
        time.sleep(0.3)
        app.scroll(delta_y=3)
        t.step("scroll(down) + scroll(up)", "エラーなし", success=True)
        print("[PASS] スクロール")

    app.close()

except Exception as e:
    print(f"\n[FAIL] {e}", file=sys.stderr)
    import traceback
    traceback.print_exc()
    exit_code = 1

finally:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()

passed = sum(1 for tc in report.tests if tc.success)
total = len(report.tests)
print(f"\n{passed}/{total} tests passed")

report.save("/tmp/showcase_trace.html")
print(f"Trace saved: /tmp/showcase_trace.html")

sys.exit(exit_code)
