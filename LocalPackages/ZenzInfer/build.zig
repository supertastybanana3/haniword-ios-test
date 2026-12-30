const std = @import("std");

fn addTests(b: *std.Build, check: *std.Build.Step, module: *std.Build.Module) void {
    const run = b.addRunArtifact(b.addTest(.{
        .root_module = module,
        .use_llvm = true,
    }));
    // The optional GGUF can appear or change between runs without a source change.
    run.has_side_effects = true;
    check.dependOn(&run.step);
}

fn createDependentModule(
    b: *std.Build,
    path: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    engine: *std.Build.Module,
) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(path),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "zenzinfer", .module = engine }},
    });
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    var kernel_target = target;
    // HaniWord: the same choice for iOS (upstream only does this for macOS).
    if ((target.result.os.tag == .macos or target.result.os.tag == .ios) and target.result.cpu.has(.aarch64, .dotprod)) {
        // Apple CPU tuning inserts many prefetches and spills in unrolled SDOT loops.
        var query = target.query;
        query.cpu_model = .{ .explicit = &std.Target.aarch64.cpu.generic };
        query.cpu_features_add = std.Target.aarch64.featureSet(&.{ .dotprod, .fullfp16, .lse });
        kernel_target = b.resolveTargetQuery(query);
    }

    const engine = b.addModule("zenzinfer", .{
        .root_source_file = b.path("src/root.zig"),
        .target = kernel_target,
        .optimize = optimize,
        .link_libc = true,
    });

    const c_lib = b.addLibrary(.{
        .name = "zenzinfer",
        .linkage = .static,
        .root_module = createDependentModule(b, "src/c.zig", target, optimize, engine),
        .use_llvm = true,
    });
    if (target.result.os.tag.isDarwin() and optimize == .fast) c_lib.root_module.strip = true;
    c_lib.installHeader(b.path("include/zenzinfer.h"), "zenzinfer.h");
    const install_static = b.addInstallArtifact(c_lib, .{});
    b.getInstallStep().dependOn(&install_static.step);
    b.step("static", "Build the static C library").dependOn(&install_static.step);

    const c_shared = b.addLibrary(.{
        // Avoid colliding with the managed ZenzInfer.dll assembly on case-insensitive Windows.
        .name = if (target.result.os.tag == .windows) "libzenzinfer" else "zenzinfer",
        .linkage = .dynamic,
        .root_module = createDependentModule(b, "src/c.zig", target, optimize, engine),
        .use_llvm = true,
    });
    b.getInstallStep().dependOn(&b.addInstallArtifact(c_shared, .{
        .implib_dir = if (target.result.os.tag == .windows) .{ .override = .bin } else .default,
    }).step);

    const check = b.step("test", "Run unit, IME and C ABI tests");

    const header = b.addTranslateC(.{
        .root_source_file = b.path("include/zenzinfer.h"),
        .target = target,
        .optimize = optimize,
    });
    const c_api_test = b.createModule(.{
        .root_source_file = b.path("tests/c_api.zig"),
        .target = target,
        .optimize = optimize,
    });
    c_api_test.addImport("zenzinfer.h", header.createModule());
    c_api_test.linkLibrary(c_lib);

    const ime_test = b.createModule(.{
        .root_source_file = b.path("tests/ime.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zenzinfer", .module = engine }},
    });

    addTests(b, check, c_api_test);
    addTests(b, check, ime_test);
    addTests(b, check, engine);
}
