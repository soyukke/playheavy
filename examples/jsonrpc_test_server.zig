// JSON-RPC 2.0 プロトコル検証用テストサーバー
//
// Inspector SDK の全メソッドを網羅的にテストするためのサーバー。
// button, text, text_field の各ロールを持つ要素を登録し、
// setReady() で health の ready=true を返す。
//
// 使い方:
//   # ターミナル 1: サーバー起動
//   zig build example-jsonrpc-test
//
//   # ターミナル 2: テスト実行
//   PYTHONPATH=python python examples/test_jsonrpc.py

const std = @import("std");
const playheavy = @import("playheavy");
const Inspector = playheavy.inspector.Inspector;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    std.debug.print("JSON-RPC 2.0 検証テストサーバー\n", .{});
    std.debug.print("ポート 9274 で待ち受け中...\n\n", .{});

    var inspector = try Inspector.init(allocator, .{});
    defer inspector.deinit();

    // テスト用 UI 要素を登録
    _ = try inspector.register(.{
        .role = .button,
        .name = "TestButton",
        .bounds = .{ .x = 100, .y = 200, .width = 80, .height = 30 },
    });
    std.debug.print("  登録: [0] button \"TestButton\"\n", .{});

    _ = try inspector.register(.{
        .role = .text,
        .name = "StatusText",
        .bounds = .{ .x = 10, .y = 10, .width = 200, .height = 30 },
        .text = "Ready",
    });
    std.debug.print("  登録: [1] text \"StatusText\"\n", .{});

    _ = try inspector.register(.{
        .role = .text_field,
        .name = "InputField",
        .bounds = .{ .x = 10, .y = 60, .width = 300, .height = 30 },
        .text = "",
    });
    std.debug.print("  登録: [2] text_field \"InputField\"\n", .{});

    _ = try inspector.register(.{
        .role = .button,
        .name = "SubmitButton",
        .bounds = .{ .x = 320, .y = 60, .width = 80, .height = 30 },
    });
    std.debug.print("  登録: [3] button \"SubmitButton\"\n", .{});

    // ready 状態にする
    inspector.setReady();
    std.debug.print("\nsetReady() — health.ready=true\n", .{});

    std.debug.print("Ctrl+C で停止\n\n", .{});

    // テストが接続してくるのを待つ
    while (true) {
        std.Thread.sleep(1_000_000_000);
    }
}
