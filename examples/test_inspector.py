#!/usr/bin/env python3
"""Inspector プロトコル E2E テストデモ

Inspector SDK を組み込んだアプリに接続してテストする。

使い方:
    # ターミナル 1: ゲーム側 (Inspector サーバー)
    zig build example-inspector

    # ターミナル 2: テスト側
    PYTHONPATH=python python examples/test_inspector.py
"""

from playheavy import App

with App.connect(port=9274) as app:
    print("Inspector に接続しました")

    # 要素一覧を取得
    elements = app.list_elements()
    print(f"登録要素: {len(elements)} 件")
    for elem in elements:
        print(f"  [{elem['eid']}] {elem['role']} \"{elem['name']}\"")

    # 名前で要素を検索
    start_btn = app.find(name="Start")
    print(f"\n'Start' ボタン: eid={start_btn['eid']}")

    # テキスト取得
    score = app.get_text(name="Score")
    print(f"Score: {score}")

    hp = app.get_text(name="HP")
    print(f"HP: {hp}")

    # ボタンクリック (CGEvent を送信 — ゲームウィンドウが前面にある場合のみ有効)
    # app.click(name="Start")
    # print("Start をクリックしました")

    print("\nAll tests passed!")
