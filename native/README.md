# EmojiRender

`EmojiRender.exe` opens exactly one font face: `--font FILE` creates a private DirectWrite collection containing that file alone, and installs an empty fallback object on every text format. `--font @system` is only for post-reboot verification of the system `Segoe UI Emoji` face. In verification mode, a shaped glyph index of zero (`.notdef`) or a transparent render fails the command.

The renderer uses DirectWrite shaping and Direct2D `ID2D1DeviceContext4::DrawTextLayout` with `D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT` on a transparent BGRA Direct3D target. It exercises Windows' COLR/CPAL and CBDT/CBLC rendering paths. `colorPixels` counts chromatic pixels for the caller's assertions about known-color samples. `glyphIndices` records every glyph in the actual `IDWriteTextLayout::Draw` runs before color expansion. `visibleGlyphIndices` keeps glyphs with a layout advance or drawable artwork, including zero-advance combining marks. `visibleGlyphCount` gives the length of that list. The builder checks the sole visible GID of each donor at every strike. `--diagnose` prints both the actual layout run and a standalone `IDWriteTextAnalyzer` run.

The default mode writes `render.json` and tight alpha-cropped PNG files. `--metrics-only` writes `render.json` after the same draw and pixel readback. Every size retains the same metrics in the `images` array with the PNG `path` omitted. The full sequence check uses this mode. Donor strikes and smoke previews use the default mode.

The desktop comparison uses --preview for one size and one private font. A missing glyph produces an item with missing set to true and no images. Other items continue rendering. The manifest uses the preview status and is never a verification result.

At 96 DPI, `size` is the DirectWrite em size in pixels. `advance` sums the natural horizontal advances before cropping. `offsetX` measures the left edge of the alpha bounds from the glyph-run origin. `offsetY` measures the top edge above the baseline. The manifest also records pixel bounds, `inkPixels`, `colorPixels`, and `fontmatch.facePath`.

Build on a machine with Visual Studio 2022 Professional and Windows SDK:

```cmd
cd native
build-EmojiRender.cmd
```
