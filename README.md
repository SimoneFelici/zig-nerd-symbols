# zig-nerd-symbols

Zig package for optimizing the embedding of Nerd Font symbols

At build time it subsets the [Symbols Nerd Font](https://github.com/ryanoasis/nerd-fonts) to the glyphs you choose, so only those end up in your binary.

## Installation

Requires Zig 0.17.1.

Add the `zig-nerd-symbols` package to your `build.zig.zon`:

```bash
zig fetch --save git+https://github.com/SimoneFelici/zig-nerd-symbols
```

You can then import nerd_symbols in your build.zig with:

```zig
const nerd = b.dependency("zig_nerd_symbols", .{});
exe.root_module.addImport("nerd_symbols", nerd.module("nerd_symbols"));
```

## Configuration

| Option | Default | |
|---|---|---|
| `glyphs` | none | glyphs to include |
| `sets` | none | glyph sets to include |
| `mono` | `false` | use the monospaced font |

Without `glyphs` and `sets` the whole font is included.

For example, we can create a monospace font with only the `md` glyphs + `fa-fire` and `oct-cpu`:

```zig
const glyphs: []const []const u8 = &.{ "fa-fire", "oct-cpu" };
const sets: []const []const u8 = &.{"md"};

const nerd = b.dependency("zig_nerd_symbols", .{
    .glyphs = glyphs,
    .sets = sets,
    .mono = true,
});
```

## Usage

```zig
const nerd = @import("nerd_symbols");

nerd.font                       // the subset font
nerd.glyphs.md_battery_charging // "\u{f0084}"
```
> [!NOTE]
> In Zig, the `-` in the glyph names is replaced by `_`.
