// Calculator E2E テスト — 高レベル App API デモ
//
// 使い方:
//   open -a Calculator
//   zig build example-app -- $(pgrep Calculator)

const std = @import("std");
const playheavy = @import("playheavy");
const App = playheavy.app.App;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len < 2) {
        std.debug.print("Usage: app_example <pid>\n  open -a Calculator && app_example $(pgrep Calculator)\n", .{});
        std.process.exit(1);
    }

    const pid = std.fmt.parseInt(c_int, args[1], 10) catch {
        std.debug.print("Error: invalid PID: {s}\n", .{args[1]});
        std.process.exit(1);
    };

    var app = App.init(allocator, pid) catch {
        std.debug.print("Error: could not connect to app (pid={d})\n", .{pid});
        std.process.exit(1);
    };
    defer app.deinit();

    std.debug.print("Connected to app (pid={d})\n", .{pid});

    // 5 + 3 = を計算
    const buttons = [_][]const u8{ "AC", "5", "+", "3", "=" };
    for (buttons) |btn| {
        app.clickByText(btn) catch |e| {
            std.debug.print("Error: clickByText(\"{s}\") failed: {s}\n", .{ btn, @errorName(e) });
            std.process.exit(1);
        };
        std.debug.print("Clicked: {s}\n", .{btn});
        std.Thread.sleep(300_000_000); // 300ms 待機
    }

    // スクリーンショット比較
    const result = app.assertScreenshot("calculator_5_plus_3", 0.99) catch |e| {
        std.debug.print("Error: assertScreenshot failed: {s}\n", .{@errorName(e)});
        std.process.exit(1);
    };
    std.debug.print("Screenshot: match_ratio={d:.4}\n", .{result.match_ratio});

    std.debug.print("\nAll tests passed!\n", .{});
}
