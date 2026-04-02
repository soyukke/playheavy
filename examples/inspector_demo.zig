// Inspector SDK デモ — ゲームアプリ側のシミュレーション
//
// 仮想的な「ゲーム」の UI 要素を Inspector に登録し、
// playheavy テストランナーからの操作を待ち受ける。
//
// 使い方:
//   # ターミナル 1: ゲーム側 (Inspector サーバー)
//   zig build example-inspector
//
//   # ターミナル 2: テスト側 (Python)
//   PYTHONPATH=python python examples/test_inspector.py

const std = @import("std");
const playheavy = @import("playheavy");
const Inspector = playheavy.inspector.Inspector;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    std.debug.print("Inspector SDK デモ — 仮想ゲーム\n", .{});
    std.debug.print("ポート 9274 で待ち受け中...\n\n", .{});

    var inspector = try Inspector.init(allocator, .{});
    defer inspector.deinit();

    // ゲーム UI 要素を登録
    _ = try inspector.register(.{
        .role = .button,
        .name = "Start",
        .bounds = .{ .x = 400, .y = 300, .width = 120, .height = 40 },
    });
    std.debug.print("  登録: [0] button \"Start\" (400, 300, 120x40)\n", .{});

    _ = try inspector.register(.{
        .role = .button,
        .name = "Settings",
        .bounds = .{ .x = 400, .y = 360, .width = 120, .height = 40 },
    });
    std.debug.print("  登録: [1] button \"Settings\" (400, 360, 120x40)\n", .{});

    _ = try inspector.register(.{
        .role = .text,
        .name = "Score",
        .bounds = .{ .x = 10, .y = 10, .width = 200, .height = 30 },
        .text = "Score: 0",
    });
    std.debug.print("  登録: [2] text \"Score\" (10, 10, 200x30)\n", .{});

    const hp_eid = try inspector.register(.{
        .role = .text,
        .name = "HP",
        .bounds = .{ .x = 10, .y = 50, .width = 200, .height = 30 },
        .text = "HP: 100",
    });
    std.debug.print("  登録: [3] text \"HP\" (10, 50, 200x30)\n", .{});

    std.debug.print("\nCtrl+C で停止\n", .{});

    // ゲームループをシミュレーション: HP を減少させる
    var hp: i32 = 100;
    while (true) {
        std.Thread.sleep(1_000_000_000); // 1秒
        hp -= 5;
        if (hp < 0) hp = 100;

        var text_buf: [32]u8 = undefined;
        const hp_text = std.fmt.bufPrint(&text_buf, "HP: {d}", .{hp}) catch continue;
        inspector.updateText(hp_eid, hp_text) catch {};
    }
}
