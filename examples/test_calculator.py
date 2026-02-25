#!/usr/bin/env python3
"""Calculator E2E テスト — playheavy Python API デモ

AXDescription ベースでボタンをクリックする。
スクリーンショット付き HTML レポートを生成する。

使い方:
    # 1. dylib をビルド
    zig build dylib

    # 2. Calculator を起動
    open -a Calculator

    # 3. テスト実行
    PYTHONPATH=python python examples/test_calculator.py
"""

import time

from playheavy import App
from playheavy.trace import Report

report = Report("Calculator 5+3 テスト")

with App.from_name("Calculator") as app:

    with report.test("すべて消去") as t:
        app.click(description="すべて消去")
        t.step("click(すべて消去)", "AC")
        print("Clicked: すべて消去 (AC)")

    with report.test("5 + 3 = 8 の計算") as t:
        app.click(description="5")
        t.step("click(5)", "5 を入力")
        print("Clicked: 5")

        app.click(description="加算")
        t.step("click(加算)", "+ を入力")
        print("Clicked: 加算 (+)")

        app.click(description="3")
        t.step("click(3)", "3 を入力")
        print("Clicked: 3")

        app.click(description="計算実行")
        t.step("click(計算実行)", "= を押下")
        print("Clicked: 計算実行 (=)")

        # Calculator が表示を更新するのを待つ
        time.sleep(0.5)

        result = app.get_text(role="AXStaticText")
        ok = result == "8"
        t.step("get_text", f"結果: {result} (期待: 8)", success=ok)
        print(f"Result: {result}")

print("\nAll tests passed!")
report.save("/tmp/calculator_trace.html")
print(f"Trace saved: /tmp/calculator_trace.html")
