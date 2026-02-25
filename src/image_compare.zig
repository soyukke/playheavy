// 画像比較 (Visual Regression)
//
// CGBitmapContext で RGBA 正規化したピクセルバッファ同士を比較し、
// match_ratio (0.0〜1.0) と差分ヒートマップを生成する。

const std = @import("std");
const c = @import("ax/bindings.zig");
const cf = @import("ax/cf.zig");
const screenshot = @import("screenshot.zig");

/// 比較対象の矩形領域。省略時は画像全体。
pub const Region = struct {
    x: usize,
    y: usize,
    width: usize,
    height: usize,
};

/// RGBA 8bit ピクセルバッファ。
pub const PixelBuffer = struct {
    data: []u8,
    width: usize,
    height: usize,
    allocator: std.mem.Allocator,

    pub fn deinit(self: PixelBuffer) void {
        self.allocator.free(self.data);
    }

    /// 指定座標の RGBA ピクセルへのスライスを返す。
    pub fn pixelAt(self: PixelBuffer, x: usize, y: usize) []const u8 {
        const idx = (y * self.width + x) * 4;
        return self.data[idx..][0..4];
    }
};

/// 比較結果。
pub const CompareResult = struct {
    match_ratio: f64,
    total_pixels: usize,
    matching_pixels: usize,
    diff_pixels: usize,
    max_channel_diff: u8,
    avg_channel_diff: f64,
};

/// assertScreenshot のオプション。
pub const AssertScreenshotOptions = struct {
    baseline_dir: []const u8 = "screenshots/baseline",
    diff_dir: []const u8 = "screenshots/diff",
    per_pixel_threshold: u8 = 2,
    region: ?Region = null,
};

/// CGImage を RGBA 8bit の PixelBuffer に変換する。
/// CGBitmapContext に再描画して色空間・アルファを正規化する。
pub fn getPixels(allocator: std.mem.Allocator, image: c.CGImageRef) !PixelBuffer {
    const width = c.CGImageGetWidth(image);
    const height = c.CGImageGetHeight(image);

    if (width == 0 or height == 0) return error.InvalidImage;

    const bytes_per_row = width * 4;
    const buf_size = bytes_per_row * height;
    const buf = try allocator.alloc(u8, buf_size);
    errdefer allocator.free(buf);

    const color_space = c.CGColorSpaceCreateDeviceRGB() orelse return error.Failure;
    defer c.CGColorSpaceRelease(color_space);

    const ctx = c.CGBitmapContextCreate(
        buf.ptr,
        width,
        height,
        8,
        bytes_per_row,
        color_space,
        c.kCGImageAlphaPremultipliedLast,
    ) orelse return error.Failure;
    defer c.CGContextRelease(ctx);

    // CGImage を RGBA コンテキストに描画 (色空間正規化)
    const rect = c.CGRect{
        .origin = .{ .x = 0, .y = 0 },
        .size = .{ .width = @floatFromInt(width), .height = @floatFromInt(height) },
    };
    c.CGContextDrawImage(ctx, rect, image);

    return .{
        .data = buf,
        .width = width,
        .height = height,
        .allocator = allocator,
    };
}

/// 2つの PixelBuffer をピクセル単位で比較する。
/// per_pixel_threshold: 各チャネルの許容差 (デフォルト 2)。
pub fn compare(a: PixelBuffer, b: PixelBuffer, per_pixel_threshold: u8, region: ?Region) CompareResult {
    // 比較範囲の決定
    const rx = if (region) |r| r.x else 0;
    const ry = if (region) |r| r.y else 0;
    const rw = if (region) |r| r.width else @min(a.width, b.width);
    const rh = if (region) |r| r.height else @min(a.height, b.height);

    var matching: usize = 0;
    var total: usize = 0;
    var max_diff: u8 = 0;
    var sum_diff: u64 = 0;

    for (0..rh) |dy| {
        const y = ry + dy;
        if (y >= a.height or y >= b.height) break;

        for (0..rw) |dx| {
            const x = rx + dx;
            if (x >= a.width or x >= b.width) break;

            total += 1;

            const pa = a.pixelAt(x, y);
            const pb = b.pixelAt(x, y);

            var pixel_match = true;
            for (0..3) |ch| {
                const diff = absDiff(pa[ch], pb[ch]);
                if (diff > max_diff) max_diff = diff;
                sum_diff += diff;
                if (diff > per_pixel_threshold) pixel_match = false;
            }

            if (pixel_match) matching += 1;
        }
    }

    const diff_pixels = total - matching;
    const avg_diff: f64 = if (total > 0)
        @as(f64, @floatFromInt(sum_diff)) / @as(f64, @floatFromInt(total * 3))
    else
        0.0;

    return .{
        .match_ratio = if (total > 0) @as(f64, @floatFromInt(matching)) / @as(f64, @floatFromInt(total)) else 1.0,
        .total_pixels = total,
        .matching_pixels = matching,
        .diff_pixels = diff_pixels,
        .max_channel_diff = max_diff,
        .avg_channel_diff = avg_diff,
    };
}

/// 差分ヒートマップ CGImage を生成する。
/// 差分ピクセルは赤、一致ピクセルは暗く表示。
pub fn generateDiffImage(allocator: std.mem.Allocator, a: PixelBuffer, b: PixelBuffer) !DiffImageResult {
    const width = @min(a.width, b.width);
    const height = @min(a.height, b.height);
    const bytes_per_row = width * 4;
    const buf_size = bytes_per_row * height;
    const buf = try allocator.alloc(u8, buf_size);
    errdefer allocator.free(buf);

    for (0..height) |y| {
        for (0..width) |x| {
            const pa = a.pixelAt(x, y);
            const pb = b.pixelAt(x, y);
            const idx = (y * width + x) * 4;

            const dr = absDiff(pa[0], pb[0]);
            const dg = absDiff(pa[1], pb[1]);
            const db = absDiff(pa[2], pb[2]);
            const max_ch = @max(dr, @max(dg, db));

            if (max_ch > 2) {
                // 差分ピクセル: 赤 (差分の強度に応じて)
                const intensity = @min(@as(u16, max_ch) * 4, 255);
                buf[idx + 0] = @intCast(intensity); // R
                buf[idx + 1] = 0; // G
                buf[idx + 2] = 0; // B
                buf[idx + 3] = 255; // A
            } else {
                // 一致ピクセル: 暗めの原画
                buf[idx + 0] = pa[0] / 3;
                buf[idx + 1] = pa[1] / 3;
                buf[idx + 2] = pa[2] / 3;
                buf[idx + 3] = 255;
            }
        }
    }

    const color_space = c.CGColorSpaceCreateDeviceRGB() orelse {
        allocator.free(buf);
        return error.Failure;
    };
    defer c.CGColorSpaceRelease(color_space);

    const ctx = c.CGBitmapContextCreate(
        buf.ptr,
        width,
        height,
        8,
        bytes_per_row,
        color_space,
        c.kCGImageAlphaPremultipliedLast,
    ) orelse {
        allocator.free(buf);
        return error.Failure;
    };

    const image = c.CGBitmapContextCreateImage(ctx) orelse {
        c.CGContextRelease(ctx);
        allocator.free(buf);
        return error.Failure;
    };

    // ctx は解放するが buf は CGImage がコピーしているので解放可能
    c.CGContextRelease(ctx);
    allocator.free(buf);

    return .{ .image = image };
}

pub const DiffImageResult = struct {
    image: c.CGImageRef,

    pub fn deinit(self: DiffImageResult) void {
        c.CGImageRelease(self.image);
    }
};

/// CGImage を PNG ファイルとして保存する。
pub fn savePng(image: c.CGImageRef, path: []const u8) !void {
    const png_data = try screenshot.imageToPng(image);
    defer png_data.deinit();

    const data_slice = png_data.slice();

    // ディレクトリを作成
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |sep| {
        const dir_path = path[0..sep];
        std.fs.cwd().makePath(dir_path) catch {};
    }

    const file = try std.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(data_slice);
}

/// PNG ファイルを読み込んで CGImage を返す。
/// 呼び出し側で CGImageRelease する必要がある。
pub fn loadPng(path: []const u8) !c.CGImageRef {
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const stat = try file.stat();
    const file_size: usize = @intCast(stat.size);
    const allocator = std.heap.page_allocator;
    const file_data = try allocator.alloc(u8, file_size);
    defer allocator.free(file_data);

    const bytes_read = try file.readAll(file_data);
    if (bytes_read != file_size) return error.Failure;

    const cf_data = c.CFDataCreate(
        c.kCFAllocatorDefault,
        file_data.ptr,
        @intCast(file_size),
    ) orelse return error.Failure;
    defer cf.release(cf_data);

    const source = c.CGImageSourceCreateWithData(cf_data, null) orelse return error.Failure;
    defer cf.release(source);

    const image = c.CGImageSourceCreateImageAtIndex(source, 0, null) orelse return error.Failure;
    return image;
}

/// スクリーンショットをベースラインと比較する。
/// ベースラインが存在しない場合は現在のキャプチャを保存して成功とする。
pub fn assertScreenshot(
    allocator: std.mem.Allocator,
    window_id: c.CGWindowID,
    name: []const u8,
    threshold: f64,
    options: AssertScreenshotOptions,
) !CompareResult {
    // 現在のスクリーンショットをキャプチャ
    const capture = try screenshot.captureWindow(window_id);
    defer capture.deinit();

    const current = try getPixels(allocator, capture.image);
    defer current.deinit();

    // ベースラインパスを構築
    var baseline_path_buf: [1024]u8 = undefined;
    const baseline_path = std.fmt.bufPrint(&baseline_path_buf, "{s}/{s}.png", .{ options.baseline_dir, name }) catch return error.Failure;

    // ベースラインが存在するか確認
    if (std.fs.cwd().access(baseline_path, .{})) {
        // ベースラインが存在する場合: 比較
        const baseline_image = try loadPng(baseline_path);
        defer c.CGImageRelease(baseline_image);

        const baseline = try getPixels(allocator, baseline_image);
        defer baseline.deinit();

        const result = compare(current, baseline, options.per_pixel_threshold, options.region);

        // 閾値を下回る場合は差分画像を保存
        if (result.match_ratio < threshold) {
            var diff_path_buf: [1024]u8 = undefined;
            const diff_path = std.fmt.bufPrint(&diff_path_buf, "{s}/{s}_diff.png", .{ options.diff_dir, name }) catch return error.Failure;

            const diff = try generateDiffImage(allocator, current, baseline);
            defer diff.deinit();
            savePng(diff.image, diff_path) catch {};

            // 実際のスクリーンショットも保存
            var actual_path_buf: [1024]u8 = undefined;
            const actual_path = std.fmt.bufPrint(&actual_path_buf, "{s}/{s}_actual.png", .{ options.diff_dir, name }) catch return error.Failure;
            savePng(capture.image, actual_path) catch {};
        }

        return result;
    } else |_| {
        // ベースラインが存在しない場合: 保存して成功
        try savePng(capture.image, baseline_path);

        return .{
            .match_ratio = 1.0,
            .total_pixels = current.width * current.height,
            .matching_pixels = current.width * current.height,
            .diff_pixels = 0,
            .max_channel_diff = 0,
            .avg_channel_diff = 0.0,
        };
    }
}

// --- ユーティリティ ---

fn absDiff(a: u8, b: u8) u8 {
    return if (a > b) a - b else b - a;
}

// --- テスト ---

test "compare: 同一バッファ" {
    const allocator = std.testing.allocator;
    const data = try allocator.alloc(u8, 4 * 4 * 4); // 4x4 RGBA
    defer allocator.free(data);
    @memset(data, 128);

    const data2 = try allocator.dupe(u8, data);
    defer allocator.free(data2);

    const a: PixelBuffer = .{ .data = data, .width = 4, .height = 4, .allocator = allocator };
    const b: PixelBuffer = .{ .data = data2, .width = 4, .height = 4, .allocator = allocator };

    const result = compare(a, b, 2, null);
    try std.testing.expectEqual(@as(f64, 1.0), result.match_ratio);
    try std.testing.expectEqual(@as(usize, 16), result.total_pixels);
    try std.testing.expectEqual(@as(usize, 0), result.diff_pixels);
}

test "compare: 完全に異なるバッファ" {
    const allocator = std.testing.allocator;
    const data_a = try allocator.alloc(u8, 2 * 2 * 4);
    defer allocator.free(data_a);
    @memset(data_a, 0);

    const data_b = try allocator.alloc(u8, 2 * 2 * 4);
    defer allocator.free(data_b);
    @memset(data_b, 255);

    const a: PixelBuffer = .{ .data = data_a, .width = 2, .height = 2, .allocator = allocator };
    const b: PixelBuffer = .{ .data = data_b, .width = 2, .height = 2, .allocator = allocator };

    const result = compare(a, b, 2, null);
    try std.testing.expectEqual(@as(f64, 0.0), result.match_ratio);
    try std.testing.expectEqual(@as(usize, 4), result.diff_pixels);
    try std.testing.expectEqual(@as(u8, 255), result.max_channel_diff);
}

test "compare: threshold 内の差分は一致とみなす" {
    const allocator = std.testing.allocator;
    const data_a = try allocator.alloc(u8, 1 * 1 * 4);
    defer allocator.free(data_a);
    data_a[0] = 100;
    data_a[1] = 100;
    data_a[2] = 100;
    data_a[3] = 255;

    const data_b = try allocator.alloc(u8, 1 * 1 * 4);
    defer allocator.free(data_b);
    data_b[0] = 101;
    data_b[1] = 102;
    data_b[2] = 99;
    data_b[3] = 255;

    const a: PixelBuffer = .{ .data = data_a, .width = 1, .height = 1, .allocator = allocator };
    const b: PixelBuffer = .{ .data = data_b, .width = 1, .height = 1, .allocator = allocator };

    const result = compare(a, b, 2, null);
    try std.testing.expectEqual(@as(f64, 1.0), result.match_ratio);
}

test "compare: Region 指定" {
    const allocator = std.testing.allocator;
    // 4x4 のバッファを作成、左上 2x2 だけ異なる
    const data_a = try allocator.alloc(u8, 4 * 4 * 4);
    defer allocator.free(data_a);
    @memset(data_a, 100);

    const data_b = try allocator.dupe(u8, data_a);
    defer allocator.free(data_b);

    // (0,0) と (1,1) を変更
    data_b[0] = 200; // (0,0) R

    const a: PixelBuffer = .{ .data = data_a, .width = 4, .height = 4, .allocator = allocator };
    const b: PixelBuffer = .{ .data = data_b, .width = 4, .height = 4, .allocator = allocator };

    // 右下 2x2 だけ比較 → 一致するはず
    const result = compare(a, b, 2, .{ .x = 2, .y = 2, .width = 2, .height = 2 });
    try std.testing.expectEqual(@as(f64, 1.0), result.match_ratio);
}

test "absDiff" {
    try std.testing.expectEqual(@as(u8, 0), absDiff(100, 100));
    try std.testing.expectEqual(@as(u8, 50), absDiff(100, 150));
    try std.testing.expectEqual(@as(u8, 50), absDiff(150, 100));
    try std.testing.expectEqual(@as(u8, 255), absDiff(0, 255));
}
