const std = @import("std");

pub fn build(b: *std.Build) void {
    const mono = b.option(bool, "mono", "Use the monospaced font") orelse false;
    const sets = b.option([]const []const u8, "sets", "Glyph sets to include, like md") orelse &.{};
    const glyphs = b.option([]const []const u8, "glyphs", "Glyphs to include, like fa-memory") orelse &.{};

    const fonts = b.dependency("nerd_fonts", .{});

    const subset = b.addExecutable(.{
        .name = "subset",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/subset.zig"),
            .target = b.graph.host,
        }),
    });

    const options = b.addOptions();
    options.addOption([]const []const u8, "sets", sets);
    options.addOption([]const []const u8, "glyphs", glyphs);
    subset.root_module.addOptions("options", options);

    const run = b.addRunArtifact(subset);
    run.addFileArg(fonts.path(if (mono) "SymbolsNerdFontMono-Regular.ttf" else "SymbolsNerdFont-Regular.ttf"));
    const font = run.addOutputFileArg("font.ttf");
    const constants = run.addOutputFileArg("glyphs.zig");

    const mod = b.addModule("nerd_symbols", .{
        .root_source_file = b.path("src/root.zig"),
    });
    mod.addAnonymousImport("font", .{ .root_source_file = font });
    mod.addAnonymousImport("glyphs", .{ .root_source_file = constants });

    b.getInstallStep().dependOn(&b.addInstallFile(font, "font.ttf").step);
    b.getInstallStep().dependOn(&b.addInstallFile(constants, "glyphs.zig").step);

    subset.root_module.addAnonymousImport("regular", .{ .root_source_file = fonts.path("SymbolsNerdFont-Regular.ttf") });
    subset.root_module.addAnonymousImport("mono", .{ .root_source_file = fonts.path("SymbolsNerdFontMono-Regular.ttf") });

    const tests = b.addTest(.{
        .root_module = subset.root_module,
    });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
}
