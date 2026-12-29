const std = @import("std");
const options = @import("options");

const Tag = enum { head, maxp, hhea, hmtx, loca, glyf, cmap, post, name, @"OS/2" };

/// Returns the TTF table as a slice
fn table(font: []const u8, tag: Tag) ?[]const u8 {
    const num_tables = std.mem.readInt(u16, font[4..6], .big);
    for (0..num_tables) |i| {
        const record = font[12 + i * 16 ..][0..16];
        if (std.mem.eql(u8, record[0..4], @tagName(tag))) {
            const offset = std.mem.readInt(u32, record[8..12], .big);
            const length = std.mem.readInt(u32, record[12..16], .big);
            return font[offset..][0..length];
        }
    }
    return null;
}

/// Returns the sum of the data
fn checksum(data: []const u8) u32 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i < data.len) : (i += 4) {
        var word = [4]u8{ 0, 0, 0, 0 };
        const n = @min(4, data.len - i);
        @memcpy(word[0..n], data[i..][0..n]);
        sum +%= std.mem.readInt(u32, &word, .big);
    }
    return sum;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();

    // subset <input font> <output font> <output glyphs.zig>
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4) return error.Usage;

    const symbols = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], arena, .limited(16 * 1024 * 1024));
    const output = try subset(arena, symbols, options.sets, options.glyphs);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = output.font });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = output.constants });
}

const Output = struct { font: []const u8, constants: []const u8 };

/// Returns the subsetted font
fn subset(arena: std.mem.Allocator, symbols: []const u8, sets: []const []const u8, wanted: []const []const u8) !Output {
    // without a selection all the glyphs are kept
    const all = sets.len == 0 and wanted.len == 0;

    const head = table(symbols, .head) orelse return error.MissingTable;

    // Sanity check
    const magic = std.mem.readInt(u32, head[12..16], .big);
    if (magic != 0x5F0F3CF5) return error.InvalidFont;

    // loca offset: 0 = 16-bit, 1 = 32-bit
    const index_to_loc_format = std.mem.readInt(i16, head[50..52], .big);
    if (index_to_loc_format != 1) return error.UnsupportedFont;

    const maxp = table(symbols, .maxp) orelse return error.MissingTable;

    // the number of glyphs in the font
    const num_glyphs = std.mem.readInt(u16, maxp[4..6], .big);

    const hhea = table(symbols, .hhea) orelse return error.MissingTable;

    // number of advance widths in metrics table
    const num_of_long_hor_metrics = std.mem.readInt(u16, hhea[34..36], .big);

    if (num_of_long_hor_metrics == 0 or num_of_long_hor_metrics > num_glyphs) return error.InvalidFont;

    const loca = table(symbols, .loca) orelse return error.MissingTable;
    const glyf = table(symbols, .glyf) orelse return error.MissingTable;

    const last = std.mem.readInt(u32, loca[@as(usize, num_glyphs) * 4 ..][0..4], .big);
    if (last != glyf.len) return error.InvalidFont;

    const cmap = table(symbols, .cmap) orelse return error.MissingTable;

    // Number of encoding subtables
    const number_subtables = std.mem.readInt(u16, cmap[2..4], .big);
    const subtable = for (0..number_subtables) |i| {
        const record = cmap[4 + i * 8 ..][0..8];
        // Platform identifier
        const platform_id = std.mem.readInt(u16, record[0..2], .big);
        // Platform-specific encoding identifier
        const platform_specific_id = std.mem.readInt(u16, record[2..4], .big);
        // Offset of the mapping table
        const offset = std.mem.readInt(u32, record[4..8], .big);
        // Unicode 2.0 or later, non-BMP characters allowed
        if (platform_id == 0 and platform_specific_id == 4) break cmap[offset..];
    } else return error.MissingTable;

    const format = std.mem.readInt(u16, subtable[0..2], .big);
    if (format != 12) return error.UnsupportedFont;

    // Number of groupings which follow
    const n_groups = std.mem.readInt(u32, subtable[12..16], .big);

    // Codepoint of each glyph, 0 if it has none
    const codepoints = try arena.alloc(u32, num_glyphs);
    @memset(codepoints, 0);
    for (0..n_groups) |i| {
        const group = subtable[16 + i * 12 ..][0..12];
        // First character code in this group
        const start_char_code = std.mem.readInt(u32, group[0..4], .big);
        // Last character code in this group
        const end_char_code = std.mem.readInt(u32, group[4..8], .big);
        // Glyph index corresponding to the starting character code
        const start_glyph_code = std.mem.readInt(u32, group[8..12], .big);
        for (start_char_code..end_char_code + 1) |code| {
            codepoints[start_glyph_code + (code - start_char_code)] = @intCast(code);
        }
    }

    const post = table(symbols, .post) orelse return error.MissingTable;

    // Format of this table
    const post_format = std.mem.readInt(u32, post[0..4], .big);
    if (post_format != 0x00020000) return error.UnsupportedFont;

    // Number of glyphs
    const number_glyphs = std.mem.readInt(u16, post[32..34], .big);
    if (number_glyphs != num_glyphs) return error.InvalidFont;

    // Glyph names with length bytes, after the glyph name indexes
    var names: std.ArrayList([]const u8) = .empty;
    var pos: usize = 34 + @as(usize, number_glyphs) * 2;
    while (pos < post.len) {
        const length = post[pos];
        try names.append(arena, post[pos + 1 ..][0..length]);
        pos += @as(usize, length) + 1;
    }

    // Glyphs to keep, the missing character glyph first
    var glyphs: std.ArrayList(u16) = .empty;
    try glyphs.append(arena, 0);
    // A constant for each kept glyph with a name and a codepoint
    var constants: std.Io.Writer.Allocating = .init(arena);
    for (1..num_glyphs) |glyph| {
        // Ordinal number of this glyph in 'post' string tables
        const glyph_name_index = std.mem.readInt(u16, post[34 + glyph * 2 ..][0..2], .big);
        // the first 258 are the standard Macintosh names, not used by the symbols
        const glyph_name = if (glyph_name_index >= 258) names.items[glyph_name_index - 258] else "";

        const in_set = for (sets) |set| {
            if (std.mem.startsWith(u8, glyph_name, set) and glyph_name.len > set.len and glyph_name[set.len] == '-') break true;
        } else false;
        const is_wanted = for (wanted) |name| {
            if (std.mem.eql(u8, glyph_name, name)) break true;
        } else false;
        if (!all and !in_set and !is_wanted) continue;

        try glyphs.append(arena, @intCast(glyph));

        if (glyph_name.len == 0 or codepoints[glyph] == 0) continue;
        const id = try arena.dupe(u8, glyph_name);
        std.mem.replaceScalar(u8, id, '-', '_');
        try constants.writer.print("pub const {f} = \"\\u{{{x}}}\";\n", .{ std.zig.fmtId(id), codepoints[glyph] });
    }

    const hmtx = table(symbols, .hmtx) orelse return error.MissingTable;

    var new_glyf: std.Io.Writer.Allocating = .init(arena);
    var new_loca: std.Io.Writer.Allocating = .init(arena);
    var new_hmtx: std.Io.Writer.Allocating = .init(arena);

    for (glyphs.items) |glyph| {
        const start = std.mem.readInt(u32, loca[@as(usize, glyph) * 4 ..][0..4], .big);
        const end = std.mem.readInt(u32, loca[(@as(usize, glyph) + 1) * 4 ..][0..4], .big);

        try new_loca.writer.writeInt(u32, @intCast(new_glyf.written().len), .big);
        try new_glyf.writer.writeAll(glyf[start..end]);
        // the glyph data is word aligned
        try new_glyf.writer.splatByteAll(0, (4 - new_glyf.written().len % 4) % 4);

        if (glyph < num_of_long_hor_metrics) {
            try new_hmtx.writer.writeAll(hmtx[@as(usize, glyph) * 4 ..][0..4]);
        } else {
            // The remaining glyphs have the last advance width and only store the left side bearing
            const last_metric = (@as(usize, num_of_long_hor_metrics) - 1) * 4;
            const bearing = @as(usize, num_of_long_hor_metrics) * 4 + (@as(usize, glyph) - num_of_long_hor_metrics) * 2;
            try new_hmtx.writer.writeAll(hmtx[last_metric..][0..2]);
            try new_hmtx.writer.writeAll(hmtx[bearing..][0..2]);
        }
    }
    // the extra entry points to the end of the glyph data
    try new_loca.writer.writeInt(u32, @intCast(new_glyf.written().len), .big);

    const n: u16 = @intCast(glyphs.items.len);

    // Codepoints of the kept glyphs, sorted for the groups
    const Mapping = struct { codepoint: u32, glyph: u16 };
    var mappings: std.ArrayList(Mapping) = .empty;
    for (glyphs.items, 0..) |glyph, new_glyph| {
        if (codepoints[glyph] == 0) continue;
        try mappings.append(arena, .{ .codepoint = codepoints[glyph], .glyph = @intCast(new_glyph) });
    }
    std.mem.sort(Mapping, mappings.items, {}, struct {
        fn lessThan(_: void, a: Mapping, b: Mapping) bool {
            return a.codepoint < b.codepoint;
        }
    }.lessThan);

    var new_cmap: std.Io.Writer.Allocating = .init(arena);
    const c = &new_cmap.writer;
    // version, numberSubtables
    try c.writeInt(u16, 0, .big);
    try c.writeInt(u16, 1, .big);
    // Unicode 2.0 or later, non-BMP characters allowed, at offset 12
    try c.writeInt(u16, 0, .big);
    try c.writeInt(u16, 4, .big);
    try c.writeInt(u32, 12, .big);
    // format 12, reserved, length, language, nGroups
    try c.writeInt(u16, 12, .big);
    try c.writeInt(u16, 0, .big);
    try c.writeInt(u32, @intCast(16 + mappings.items.len * 12), .big);
    try c.writeInt(u32, 0, .big);
    try c.writeInt(u32, @intCast(mappings.items.len), .big);
    for (mappings.items) |mapping| {
        try c.writeInt(u32, mapping.codepoint, .big);
        try c.writeInt(u32, mapping.codepoint, .big);
        try c.writeInt(u32, mapping.glyph, .big);
    }

    // checkSumAdjustment is written at the end
    const new_head = try arena.dupe(u8, head);
    std.mem.writeInt(u32, new_head[8..12], 0, .big);

    const new_hhea = try arena.dupe(u8, hhea);
    std.mem.writeInt(u16, new_hhea[34..36], n, .big);

    const new_maxp = try arena.dupe(u8, maxp);
    std.mem.writeInt(u16, new_maxp[4..6], n, .big);

    // format 3.0, no glyph names
    const new_post = try arena.dupe(u8, post[0..32]);
    std.mem.writeInt(u32, new_post[0..4], 0x00030000, .big);

    const name_table = table(symbols, .name) orelse return error.MissingTable;
    const os2 = table(symbols, .@"OS/2") orelse return error.MissingTable;

    // Sorted by tag
    const tables = [_]struct { tag: *const [4]u8, data: []const u8 }{
        .{ .tag = "OS/2", .data = os2 },
        .{ .tag = "cmap", .data = new_cmap.written() },
        .{ .tag = "glyf", .data = new_glyf.written() },
        .{ .tag = "head", .data = new_head },
        .{ .tag = "hhea", .data = new_hhea },
        .{ .tag = "hmtx", .data = new_hmtx.written() },
        .{ .tag = "loca", .data = new_loca.written() },
        .{ .tag = "maxp", .data = new_maxp },
        .{ .tag = "name", .data = name_table },
        .{ .tag = "post", .data = new_post },
    };

    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;

    // sfntVersion, numTables, searchRange, entrySelector, rangeShift
    const power = std.math.floorPowerOfTwo(usize, tables.len);
    try w.writeInt(u32, 0x00010000, .big);
    try w.writeInt(u16, tables.len, .big);
    try w.writeInt(u16, @intCast(power * 16), .big);
    try w.writeInt(u16, std.math.log2_int(usize, power), .big);
    try w.writeInt(u16, @intCast(tables.len * 16 - power * 16), .big);

    // Table directory
    var offset: usize = 12 + tables.len * 16;
    for (tables) |t| {
        try w.writeAll(t.tag);
        try w.writeInt(u32, checksum(t.data), .big);
        try w.writeInt(u32, @intCast(offset), .big);
        try w.writeInt(u32, @intCast(t.data.len), .big);
        offset += std.mem.alignForward(usize, t.data.len, 4);
    }

    // Tables, each one long aligned
    var head_offset: usize = 0;
    for (tables) |t| {
        if (std.mem.eql(u8, t.tag, "head")) head_offset = out.written().len;
        try w.writeAll(t.data);
        try w.splatByteAll(0, std.mem.alignForward(usize, t.data.len, 4) - t.data.len);
    }

    const font = out.written();
    std.mem.writeInt(u32, font[head_offset + 8 ..][0..4], 0xB1B0AFBA -% checksum(font), .big);

    return .{ .font = font, .constants = constants.written() };
}

const test_fonts = [_][]const u8{ @embedFile("regular"), @embedFile("mono") };
const test_sets = [_][]const u8{
    "cod",   "custom", "dev", "extra", "fa",  "fae", "iec",  "indentation",
    "linux", "md",     "oct", "pl",    "ple", "pom", "seti", "weather",
};

fn expectValid(font: []const u8) !void {
    const n: usize = std.mem.readInt(u16, table(font, .maxp).?[4..6], .big);
    try std.testing.expectEqual(n * 4, table(font, .hmtx).?.len);
    try std.testing.expectEqual((n + 1) * 4, table(font, .loca).?.len);
    try std.testing.expectEqual(0xB1B0AFBA, checksum(font));
}

test "all" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();

    for (test_fonts) |symbols| {
        const output = try subset(arena_state.allocator(), symbols, &.{}, &.{});
        try expectValid(output.font);
        try std.testing.expectEqualSlices(u8, table(symbols, .maxp).?, table(output.font, .maxp).?);
    }
}

test "set" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    for (test_fonts) |symbols| {
        for (test_sets) |set| {
            const output = try subset(arena, symbols, &.{set}, &.{});
            try expectValid(output.font);
            try std.testing.expect(output.constants.len > 0);

            const prefix = try std.fmt.allocPrint(arena, "pub const {s}_", .{set});
            var lines = std.mem.tokenizeScalar(u8, output.constants, '\n');
            while (lines.next()) |line| try std.testing.expect(std.mem.startsWith(u8, line, prefix));
        }
    }
}

test "random glyphs" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();

    for (test_fonts) |symbols| {
        var glyphs: [test_sets.len][]const u8 = undefined;
        for (&glyphs, test_sets) |*glyph, set| {
            const all = try subset(arena, symbols, &.{set}, &.{});

            var lines = std.mem.tokenizeScalar(u8, all.constants, '\n');
            const count = std.mem.count(u8, all.constants, "\n");
            for (0..random.uintLessThan(usize, count)) |_| _ = lines.next();

            const line = lines.next().?["pub const ".len..];
            const name = try arena.dupe(u8, line[0..std.mem.findScalar(u8, line, ' ').?]);
            name[set.len] = '-';
            glyph.* = name;
        }

        const output = try subset(arena, symbols, &.{}, &glyphs);
        try expectValid(output.font);
        try std.testing.expectEqual(glyphs.len, std.mem.count(u8, output.constants, "\n"));
    }
}

test "mono glyphs width" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();

    const output = try subset(arena_state.allocator(), @embedFile("mono"), &.{"md"}, &.{});
    const hmtx = table(output.font, .hmtx).?;
    var i: usize = 0;
    while (i < hmtx.len) : (i += 4) try std.testing.expectEqualSlices(u8, hmtx[0..2], hmtx[i..][0..2]);
}
