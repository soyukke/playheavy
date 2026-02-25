#!/usr/bin/env python3
"""Counter App E2E テスト — playheavy Inspector プロトコル

Counter App に Inspector プロトコルで接続し、複数テストケースを実行する。
スクリーンショット付き HTML レポートを生成する。

使い方:
    # 1. Counter App を起動
    just counter-app

    # 2. テスト実行 (別ターミナル)
    just test-counter
"""

from playheavy import App
from playheavy.trace import Report

report = Report("Counter App E2E テスト")

with App.connect(port=9274) as app:
    print("Counter App に接続しました\n")

    # --------------------------------------------------
    with report.test("要素一覧の確認") as t:
        elements = app.list_elements()
        names = [e["name"] for e in elements]
        ok = len(elements) == 4
        t.step("list_elements", f"{len(elements)} 件: {', '.join(names)}",
               success=ok, screenshot=app.screenshot())
        assert ok, f"要素数が 4 ではない: {len(elements)}"
        print(f"[PASS] 要素一覧: {names}")

    # --------------------------------------------------
    with report.test("初期値が 0") as t:
        counter = app.get_text(name="Counter")
        ok = counter == "0"
        t.step("get_text(Counter)", f"'{counter}' == '0'",
               success=ok, screenshot=app.screenshot())
        assert ok, f"初期値が 0 ではない: {counter}"
        print(f"[PASS] 初期値: {counter}")

    # --------------------------------------------------
    with report.test("+ ボタンで 3 まで増加") as t:
        for i in range(3):
            app.click(name="+")
            counter = app.get_text(name="Counter")
            ok = counter == str(i + 1)
            t.step("click(+)", f"Counter → {counter}",
                   success=ok, screenshot=app.screenshot())
            assert ok, f"期待={i+1}, 実際={counter}"
        print(f"[PASS] +×3 → {counter}")

    # --------------------------------------------------
    with report.test("- ボタンで 2 に減少") as t:
        app.click(name="-")
        counter = app.get_text(name="Counter")
        ok = counter == "2"
        t.step("click(-)", f"Counter → {counter}",
               success=ok, screenshot=app.screenshot())
        assert ok, f"期待=2, 実際={counter}"
        print(f"[PASS] - → {counter}")

    # --------------------------------------------------
    with report.test("Reset で 0 に戻る") as t:
        app.click(name="Reset")
        counter = app.get_text(name="Counter")
        ok = counter == "0"
        t.step("click(Reset)", f"Counter → {counter}",
               success=ok, screenshot=app.screenshot())
        assert ok, f"期待=0, 実際={counter}"
        print(f"[PASS] Reset → {counter}")

print(f"\nAll {len(report.tests)} tests passed!")
report.save("/tmp/counter_trace.html")
print(f"Trace saved: /tmp/counter_trace.html")
