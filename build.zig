const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Library
    const lib_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    lib_mod.linkFramework("ApplicationServices", .{});
    lib_mod.linkFramework("CoreFoundation", .{});
    lib_mod.linkFramework("ImageIO", .{});
    lib_mod.linkFramework("Vision", .{});
    lib_mod.linkFramework("AppKit", .{});
    lib_mod.linkSystemLibrary("objc", .{});

    const lib = b.addLibrary(.{
        .name = "playheavy",
        .root_module = lib_mod,
    });
    b.installArtifact(lib);

    // Executable
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    exe_mod.linkFramework("ApplicationServices", .{});
    exe_mod.linkFramework("CoreFoundation", .{});
    exe_mod.linkFramework("ImageIO", .{});
    exe_mod.linkFramework("Vision", .{});
    exe_mod.linkFramework("AppKit", .{});
    exe_mod.linkSystemLibrary("objc", .{});

    const exe = b.addExecutable(.{
        .name = "playheavy",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const run_step = b.step("run", "Run the application");
    run_step.dependOn(&run_cmd.step);

    // Tests
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_mod.linkFramework("ApplicationServices", .{});
    test_mod.linkFramework("CoreFoundation", .{});
    test_mod.linkFramework("ImageIO", .{});
    test_mod.linkFramework("Vision", .{});
    test_mod.linkFramework("AppKit", .{});
    test_mod.linkSystemLibrary("objc", .{});

    const lib_test = b.addTest(.{
        .root_module = test_mod,
    });
    const run_lib_test = b.addRunArtifact(lib_test);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_lib_test.step);

    // Shared library for Python/C bindings
    const capi_mod = b.createModule(.{
        .root_source_file = b.path("src/capi.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    capi_mod.addImport("playheavy", lib_mod);

    const dylib = b.addLibrary(.{
        .name = "playheavy_c",
        .root_module = capi_mod,
        .linkage = .dynamic,
    });

    const dylib_install = b.addInstallArtifact(dylib, .{});
    const dylib_step = b.step("dylib", "Build shared library for Python/C bindings");
    dylib_step.dependOn(&dylib_install.step);

    // Example: app_example (high-level API)
    const app_ex_mod = b.createModule(.{
        .root_source_file = b.path("examples/app_example.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    app_ex_mod.addImport("playheavy", lib_mod);

    const app_ex_exe = b.addExecutable(.{
        .name = "app_example",
        .root_module = app_ex_mod,
    });
    b.installArtifact(app_ex_exe);

    const app_ex_run = b.addRunArtifact(app_ex_exe);
    app_ex_run.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        app_ex_run.addArgs(args);
    }

    const app_ex_step = b.step("example-app", "Run high-level App API example");
    app_ex_step.dependOn(&app_ex_run.step);

    // Example: inspector_demo (Inspector SDK)
    const insp_mod = b.createModule(.{
        .root_source_file = b.path("examples/inspector_demo.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    insp_mod.addImport("playheavy", lib_mod);

    const insp_exe = b.addExecutable(.{
        .name = "inspector_demo",
        .root_module = insp_mod,
    });
    b.installArtifact(insp_exe);

    const insp_run = b.addRunArtifact(insp_exe);
    insp_run.step.dependOn(b.getInstallStep());

    const insp_step = b.step("example-inspector", "Run Inspector SDK demo");
    insp_step.dependOn(&insp_run.step);

    // Example: jsonrpc_test_server (JSON-RPC 2.0 検証用)
    const jsonrpc_mod = b.createModule(.{
        .root_source_file = b.path("examples/jsonrpc_test_server.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    jsonrpc_mod.addImport("playheavy", lib_mod);

    const jsonrpc_exe = b.addExecutable(.{
        .name = "jsonrpc_test_server",
        .root_module = jsonrpc_mod,
    });
    b.installArtifact(jsonrpc_exe);

    const jsonrpc_run = b.addRunArtifact(jsonrpc_exe);
    jsonrpc_run.step.dependOn(b.getInstallStep());

    const jsonrpc_step = b.step("example-jsonrpc-test", "Run JSON-RPC 2.0 test server");
    jsonrpc_step.dependOn(&jsonrpc_run.step);
}
