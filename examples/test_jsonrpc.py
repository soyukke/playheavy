#!/usr/bin/env python3
"""JSON-RPC 2.0 プロトコル検証テスト

Inspector SDK の全 JSON-RPC メソッドを網羅的にテストする。

使い方:
    # ターミナル 1: テスト用サーバー起動
    zig build example-jsonrpc-test

    # ターミナル 2: テスト実行
    PYTHONPATH=python python examples/test_jsonrpc.py
"""

import json
import socket
import time
import sys


def send_rpc(sock: socket.socket, method: str, params: dict | None = None, req_id: int = 1) -> dict:
    """JSON-RPC 2.0 リクエストを送信し、レスポンスを返す"""
    request = {"jsonrpc": "2.0", "method": method, "id": req_id}
    if params is not None:
        request["params"] = params
    msg = json.dumps(request) + "\n"
    sock.sendall(msg.encode())
    data = b""
    while not data.endswith(b"\n"):
        chunk = sock.recv(4096)
        if not chunk:
            raise ConnectionError("接続が切断された")
        data += chunk
    return json.loads(data.decode())


def assert_ok(response: dict, test_name: str):
    """レスポンスにエラーがないことを確認"""
    if "error" in response:
        print(f"  [FAIL] {test_name}: {response['error']}")
        sys.exit(1)
    assert "result" in response, f"{test_name}: result が無い: {response}"


def assert_error(response: dict, test_name: str, expected_code: int | None = None):
    """レスポンスがエラーであることを確認"""
    assert "error" in response, f"{test_name}: エラー期待だが成功: {response}"
    if expected_code is not None:
        actual_code = response["error"]["code"]
        assert actual_code == expected_code, f"{test_name}: code={actual_code}, 期待={expected_code}"


passed = 0
failed = 0


def run_test(name: str, func, sock: socket.socket):
    global passed, failed
    try:
        func(sock)
        print(f"  [PASS] {name}")
        passed += 1
    except Exception as e:
        print(f"  [FAIL] {name}: {e}")
        failed += 1


# ========== テストケース ==========


def test_ping(sock):
    resp = send_rpc(sock, "ping")
    assert_ok(resp, "ping")
    assert resp["result"]["ok"] is True


def test_health(sock):
    resp = send_rpc(sock, "health")
    assert_ok(resp, "health")
    r = resp["result"]
    assert "ready" in r
    assert "element_count" in r
    assert "pid" in r
    assert r["element_count"] >= 0


def test_list(sock):
    resp = send_rpc(sock, "list")
    assert_ok(resp, "list")
    elements = resp["result"]["elements"]
    assert isinstance(elements, list)
    assert len(elements) > 0, "要素が0件"
    # 各要素に必須フィールドがあるか
    for elem in elements:
        assert "eid" in elem
        assert "role" in elem
        assert "name" in elem


def test_find_by_name(sock):
    resp = send_rpc(sock, "find", {"name": "TestButton"})
    assert_ok(resp, "find(name)")
    r = resp["result"]
    assert r["name"] == "TestButton"
    assert r["role"] == "button"


def test_find_by_role(sock):
    resp = send_rpc(sock, "find", {"role": "text_field"})
    assert_ok(resp, "find(role)")
    r = resp["result"]
    assert r["role"] == "text_field"


def test_find_not_found(sock):
    resp = send_rpc(sock, "find", {"name": "NonExistent"})
    assert_error(resp, "find(not_found)", expected_code=1)  # NOT_FOUND


def test_find_all(sock):
    resp = send_rpc(sock, "find_all", {"role": "button"})
    assert_ok(resp, "find_all")
    elements = resp["result"]["elements"]
    assert len(elements) >= 1
    for elem in elements:
        assert elem["role"] == "button"


def test_find_all_empty(sock):
    resp = send_rpc(sock, "find_all", {"role": "image"})
    assert_ok(resp, "find_all(empty)")
    elements = resp["result"]["elements"]
    assert len(elements) == 0


def test_click(sock):
    # まず eid を取得
    find_resp = send_rpc(sock, "find", {"name": "TestButton"}, req_id=10)
    assert_ok(find_resp, "click: find")
    eid = find_resp["result"]["eid"]
    # クリック
    resp = send_rpc(sock, "click", {"eid": eid}, req_id=11)
    assert_ok(resp, "click")
    r = resp["result"]
    assert "x" in r and "y" in r


def test_get_text(sock):
    # まず eid を取得
    find_resp = send_rpc(sock, "find", {"name": "StatusText"}, req_id=14)
    assert_ok(find_resp, "get_text: find")
    eid = find_resp["result"]["eid"]
    # get_text
    resp = send_rpc(sock, "get_text", {"eid": eid}, req_id=15)
    assert_ok(resp, "get_text")
    assert "text" in resp["result"]
    assert resp["result"]["text"] == "Ready", f"text={resp['result']['text']}"


def test_fill(sock):
    # text_field を探す
    find_resp = send_rpc(sock, "find", {"role": "text_field"}, req_id=20)
    assert_ok(find_resp, "fill: find")
    eid = find_resp["result"]["eid"]
    # fill
    resp = send_rpc(sock, "fill", {"eid": eid, "value": "Hello World"}, req_id=21)
    assert_ok(resp, "fill")
    # テキストが変更されたか確認
    get_resp = send_rpc(sock, "get_text", {"eid": eid}, req_id=22)
    assert_ok(get_resp, "fill: verify")
    assert get_resp["result"]["text"] == "Hello World", f"fill 後のテキスト: {get_resp['result']['text']}"


def test_type_text(sock):
    # text_field を探す
    find_resp = send_rpc(sock, "find", {"role": "text_field"}, req_id=30)
    assert_ok(find_resp, "type_text: find")
    eid = find_resp["result"]["eid"]
    # まず fill でクリア
    send_rpc(sock, "fill", {"eid": eid, "value": ""}, req_id=31)
    # type_text で追記
    resp = send_rpc(sock, "type_text", {"eid": eid, "text": "ABC"}, req_id=32)
    assert_ok(resp, "type_text")
    get_resp = send_rpc(sock, "get_text", {"eid": eid}, req_id=33)
    assert_ok(get_resp, "type_text: verify")
    assert get_resp["result"]["text"] == "ABC", f"type_text 後: {get_resp['result']['text']}"


def test_type_text_auto_detect(sock):
    """eid を省略した場合、自動で text_field を検出する"""
    # まず text_field をクリア
    find_resp = send_rpc(sock, "find", {"role": "text_field"}, req_id=40)
    eid = find_resp["result"]["eid"]
    send_rpc(sock, "fill", {"eid": eid, "value": ""}, req_id=41)
    # eid なしで type_text
    resp = send_rpc(sock, "type_text", {"text": "AutoDetected"}, req_id=42)
    assert_ok(resp, "type_text(auto)")
    get_resp = send_rpc(sock, "get_text", {"eid": eid}, req_id=43)
    assert get_resp["result"]["text"] == "AutoDetected"


def test_health_ready(sock):
    resp = send_rpc(sock, "health")
    assert_ok(resp, "health(ready)")
    assert resp["result"]["ready"] is True, "ready が true でない"


def test_subscribe_unsubscribe(sock):
    """subscribe / unsubscribe が正常に動作するか"""
    resp = send_rpc(sock, "subscribe", {"event": "text_changed"}, req_id=50)
    assert_ok(resp, "subscribe")
    resp = send_rpc(sock, "unsubscribe", {"event": "text_changed"}, req_id=51)
    assert_ok(resp, "unsubscribe")


def test_subscribe_with_eid(sock):
    """eid 指定の subscribe"""
    resp = send_rpc(sock, "subscribe", {"event": "text_changed", "eid": 0}, req_id=52)
    assert_ok(resp, "subscribe(eid)")
    resp = send_rpc(sock, "unsubscribe", {"event": "text_changed"}, req_id=53)
    assert_ok(resp, "unsubscribe(eid)")


def test_subscribe_invalid_event(sock):
    """不正なイベント名"""
    resp = send_rpc(sock, "subscribe", {"event": "invalid_event"}, req_id=54)
    assert_error(resp, "subscribe(invalid)", expected_code=4)  # UNKNOWN_EVENT


def test_unknown_method(sock):
    """未知のメソッド"""
    resp = send_rpc(sock, "nonexistent_method", {}, req_id=60)
    assert_error(resp, "unknown_method", expected_code=-32601)  # METHOD_NOT_FOUND


def test_fill_missing_value(sock):
    """fill に value パラメータがない場合"""
    find_resp = send_rpc(sock, "find", {"role": "text_field"}, req_id=61)
    eid = find_resp["result"]["eid"]
    resp = send_rpc(sock, "fill", {"eid": eid}, req_id=62)
    assert_error(resp, "fill(missing_value)", expected_code=-32602)  # INVALID_PARAMS


def test_jsonrpc_version(sock):
    """レスポンスに jsonrpc: 2.0 があるか"""
    resp = send_rpc(sock, "ping", req_id=70)
    assert resp.get("jsonrpc") == "2.0", f"jsonrpc={resp.get('jsonrpc')}"


def test_response_id_matches(sock):
    """レスポンスの id がリクエストと一致するか"""
    resp = send_rpc(sock, "ping", req_id=12345)
    assert resp.get("id") == 12345, f"id={resp.get('id')}"


def test_find_all_with_name(sock):
    """find_all で name 指定"""
    resp = send_rpc(sock, "find_all", {"name": "TestButton"}, req_id=80)
    assert_ok(resp, "find_all(name)")
    elements = resp["result"]["elements"]
    assert len(elements) == 1
    assert elements[0]["name"] == "TestButton"


def test_element_bounds(sock):
    """要素の座標情報が正しいか"""
    resp = send_rpc(sock, "find", {"name": "TestButton"}, req_id=90)
    assert_ok(resp, "element_bounds")
    r = resp["result"]
    assert "x" in r and "y" in r and "w" in r and "h" in r
    # bounds が数値であることを確認
    assert isinstance(r["x"], (int, float))
    assert isinstance(r["w"], (int, float))


# ========== メイン ==========

def main():
    port = 9274
    print(f"JSON-RPC 2.0 プロトコル検証テスト (port={port})")
    print("=" * 50)

    # 接続
    max_retries = 10
    sock = None
    for i in range(max_retries):
        try:
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            sock.connect(("127.0.0.1", port))
            break
        except ConnectionRefusedError:
            sock.close()
            sock = None
            if i < max_retries - 1:
                time.sleep(0.5)
    if sock is None:
        print(f"サーバーに接続できません (port={port})")
        sys.exit(1)

    print(f"接続成功\n")

    tests = [
        ("ping", test_ping),
        ("jsonrpc バージョン", test_jsonrpc_version),
        ("レスポンス id 一致", test_response_id_matches),
        ("health", test_health),
        ("health (ready=true)", test_health_ready),
        ("list", test_list),
        ("find (name 指定)", test_find_by_name),
        ("find (role 指定)", test_find_by_role),
        ("find (存在しない要素)", test_find_not_found),
        ("find_all (role 指定)", test_find_all),
        ("find_all (name 指定)", test_find_all_with_name),
        ("find_all (該当なし)", test_find_all_empty),
        ("click", test_click),
        ("get_text", test_get_text),
        ("fill", test_fill),
        ("type_text", test_type_text),
        ("type_text (自動検出)", test_type_text_auto_detect),
        ("要素座標", test_element_bounds),
        ("subscribe / unsubscribe", test_subscribe_unsubscribe),
        ("subscribe (eid 指定)", test_subscribe_with_eid),
        ("subscribe (不正イベント)", test_subscribe_invalid_event),
        ("未知のメソッド", test_unknown_method),
        ("fill パラメータ不足", test_fill_missing_value),
    ]

    for name, func in tests:
        run_test(name, func, sock)

    sock.close()
    print(f"\n{'=' * 50}")
    print(f"結果: {passed} passed, {failed} failed / {passed + failed} total")
    if failed > 0:
        sys.exit(1)
    print("All tests passed!")


if __name__ == "__main__":
    main()
