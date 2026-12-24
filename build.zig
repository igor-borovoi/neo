const std = @import("std");

/// Resolve the real path of a shared library, handling GNU linker scripts
/// that Zig's linker cannot parse. Uses pkg-config to find the library
/// directory, then locates the versioned .so file.
fn findNcursesLib(b: *std.Build) ?[]const u8 {
    const io = b.graph.io;

    // Try pkg-config first to get the library directory
    var out_code: u8 = undefined;
    const stdout = b.runAllowFail(
        &.{ "pkg-config", "--variable=libdir", "ncursesw" },
        &out_code,
        .ignore,
    ) catch return null;
    defer b.allocator.free(stdout);

    const libdir = std.mem.trim(u8, stdout, &std.ascii.whitespace);
    if (libdir.len == 0) return null;

    // Check if the .so is a linker script (text file) by reading its first bytes
    const so_path = b.allocator.print("{s}/libncursesw.so", .{libdir}) catch return null;
    defer b.allocator.free(so_path);

    var buf: [64]u8 = undefined;
    const head = std.Io.Dir.cwd().readFile(io, so_path, &buf) catch return null;
    // ELF files start with \x7fELF — if so, no workaround needed
    if (head.len >= 4 and std.mem.eql(u8, head[0..4], "\x7fELF")) return null;

    // It's a linker script — find the versioned .so
    const versioned = b.allocator.print("{s}/libncursesw.so.6", .{libdir}) catch return null;
    // Verify it exists
    std.Io.Dir.accessAbsolute(io, versioned, .{}) catch {
        b.allocator.free(versioned);
        return null;
    };
    return versioned;
}

fn linkNcurses(b: *std.Build, compile: *std.Build.Step.Compile, macos_sdk: ?[]const u8) void {
    const mod = compile.root_module;
    // Windows uses the Win32 console backend; no curses library involved.
    if (compile.rootModuleTarget().os.tag == .windows) return;
    const is_macos = compile.rootModuleTarget().os.tag == .macos;
    if (is_macos) {
        // With an explicit target (release CI pins macos.11.0) Zig no longer
        // finds Apple's SDK by itself; -Dmacos-sdk passes its paths along.
        if (macos_sdk) |sdk| {
            mod.addSystemIncludePath(b.graph.cwdRelativePath(b.fmt("{s}/usr/include", .{sdk})));
            mod.addLibraryPath(b.graph.cwdRelativePath(b.fmt("{s}/usr/lib", .{sdk})));
        }
        mod.linkSystemLibrary("ncurses", .{});
    } else if (findNcursesLib(b)) |lib_path| {
        mod.addObjectFile(b.graph.cwdRelativePath(lib_path));
        mod.linkSystemLibrary("tinfo", .{});
    } else {
        mod.linkSystemLibrary("ncursesw", .{});
    }
    mod.link_libc = true;
}

/// Give `mod` the translate-c modules the curses backend imports: "c"
/// (ncurses + locale) and, on macOS only, "c_term" (term.h, kept apart
/// because it defines `lines`/`cols` macros that clash with curses).
fn addCursesImports(b: *std.Build, mod: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize, macos_sdk: ?[]const u8) void {
    if (target.result.os.tag == .windows) return;

    const tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c_curses.h"),
        .target = target,
        .optimize = optimize,
    });
    if (macos_sdk) |sdk| tc.addSystemIncludePath(b.graph.cwdRelativePath(b.fmt("{s}/usr/include", .{sdk})));
    mod.addImport("c", tc.createModule());

    if (target.result.os.tag == .macos) {
        const tc_term = b.addTranslateC(.{
            .root_source_file = b.path("src/c_term.h"),
            .target = target,
            .optimize = optimize,
        });
        if (macos_sdk) |sdk| tc_term.addSystemIncludePath(b.graph.cwdRelativePath(b.fmt("{s}/usr/include", .{sdk})));
        mod.addImport("c_term", tc_term.createModule());
    }
}

/// Browser build: wasm32-freestanding module plus the static host page,
/// installed together under zig-out/web.
fn addWasmStep(b: *std.Build) void {
    const wasm_module = b.createModule(.{
        .root_source_file = b.path("src/wasm_main.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
        .optimize = .small,
    });
    const wasm_exe = b.addExecutable(.{ .name = "neo", .root_module = wasm_module });
    wasm_exe.entry = .disabled;
    wasm_exe.rdynamic = true;

    const web_dir: std.Build.InstallDir = .{ .custom = "web" };
    const wasm_step = b.step("wasm", "Build the WebAssembly bundle into zig-out/web");
    wasm_step.dependOn(&b.addInstallFileWithDir(wasm_exe.getEmittedBin(), web_dir, "neo.wasm").step);
    wasm_step.dependOn(&b.addInstallFileWithDir(b.path("web/index.html"), web_dir, "index.html").step);
    wasm_step.dependOn(&b.addInstallFileWithDir(b.path("web/neo.js"), web_dir, "neo.js").step);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const macos_sdk = b.option([]const u8, "macos-sdk", "Apple SDK path (xcrun --show-sdk-path) for explicit-target macOS builds");
    const strip = optimize != .debug;

    addWasmStep(b);

    const root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/test.zig"),
        .target = target,
        .optimize = optimize,
    });

    const bench_module = b.createModule(.{
        .root_source_file = b.path("src/benchmark.zig"),
        .target = target,
        .optimize = optimize,
    });

    addCursesImports(b, root_module, target, optimize, macos_sdk);
    addCursesImports(b, test_module, target, optimize, macos_sdk);
    addCursesImports(b, bench_module, target, optimize, macos_sdk);

    // Static file server for the wasm dev workflow. Needs no ncurses — only
    // std.Io networking.
    const serve_module = b.createModule(.{
        .root_source_file = b.path("src/serve.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });

    const exe = b.addExecutable(.{ .name = "neo-zig", .root_module = root_module });
    linkNcurses(b, exe, macos_sdk);
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    const test_exe = b.addExecutable(.{ .name = "test-neo", .root_module = test_module });
    linkNcurses(b, test_exe, macos_sdk);
    const test_cmd = b.addRunArtifact(test_exe);
    const test_step = b.step("test", "Run tests without ncurses");
    test_step.dependOn(&test_cmd.step);

    const bench_exe = b.addExecutable(.{ .name = "benchmark-neo", .root_module = bench_module });
    linkNcurses(b, bench_exe, macos_sdk);
    const bench_cmd = b.addRunArtifact(bench_exe);
    bench_cmd.addPassthruArgs();
    const bench_step = b.step("bench", "Run performance benchmark");
    bench_step.dependOn(&bench_cmd.step);

    const serve_exe = b.addExecutable(.{ .name = "neo-serve", .root_module = serve_module });
    const serve_cmd = b.addRunArtifact(serve_exe);
    serve_cmd.addPassthruArgs();
    const serve_step = b.step("serve", "Serve the wasm bundle over HTTP");
    serve_step.dependOn(&serve_cmd.step);

    // Build-and-install the server binary without running it, so dev tooling
    // can launch zig-out/bin/neo-serve directly and manage its lifetime.
    const serve_bin_step = b.step("serve-bin", "Build the wasm dev file server binary");
    serve_bin_step.dependOn(&b.addInstallArtifact(serve_exe, .{}).step);
}
