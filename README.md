<div align="center">
  <img src="docs/images/icon.png" width="128" alt="BlockPixel icon">
  <h1>BlockPixel</h1>
  <p>A native macOS editor for low-poly models and pixel art textures, based on <a href="https://github.com/JannisX11/blockbench">Blockbench</a>.</p>
</div>

![Moving an edge of a cube in Edit mode](docs/images/edit.jpg)

BlockPixel started from [Blockbench](https://github.com/JannisX11/blockbench) 5.2.4, by JannisX11 and contributors. It
rebuilds its **Generic Model** editor, and only that one, as a native Mac app written in Swift and Metal. On top of it, it
adds 3D navigation like Godot's, pixel painting like Aseprite's and UV tools like Blender's.

Built with the help of AI tools.

> [!IMPORTANT]
> - **Generic Models only.** Minecraft (Java and Bedrock), skins and the other Blockbench formats are not supported. For
>   those, use Blockbench.
> - **Files:** it opens and saves `.bbmodel` files up to **format version 5.0**, the one Blockbench 5.2.4 writes. Newer
>   files are not opened, and the app tells you why.
> - BlockPixel is an independent project, not affiliated with Blockbench. Please report its problems here, not there.

## Features

- **Modeling:** cubes, meshes, splines, billboards, armatures with vertex weights, locators, null objects and bounding
  boxes. Extrude, inset, loop cut and knife, with proportional editing and mirror modeling.
- **Painting:** on the model, on the texture, or both side by side. Pixel-perfect strokes, inks, symmetry, dithering,
  custom brushes, layers, palettes and animated textures.
- **Pixel selection:** copy, paste, move, scale and rotate a piece as many times as you want without losing quality or
  erasing what is under it.
- **UV:** unwrap by seams, smart projection, island packing (moving the texture along if you want), align, straighten and
  stitch.
- **Animation:** keyframes, timeline, graph editor, inverse kinematics and Molang expressions.
- **Export:** glTF, GLB, FBX, OBJ, STL and Collada. It remembers your last settings, so exporting again takes three keys.
- **Your way:** every shortcut can be changed, and the interface is available in 21 languages.

![Moving a pasted piece in Paint mode](docs/images/paint.jpg)

## Requirements

- **macOS 27 on a Mac with Apple silicon.** It is the only setup where BlockPixel has been tested. It may work on older
  versions of macOS or on Intel Macs, but nobody has checked yet. If you try it, please open an issue and tell us how it
  went.
- **To build:** the Command Line Tools for Xcode 26 or later (Swift 6 and the macOS 26 SDK). The full Xcode app is not
  needed.

If you don't have the tools yet:

```bash
xcode-select --install
```

## Build

```bash
git clone https://github.com/nuevocharrua/blockpixel.git
```

```bash
cd blockpixel
```

```bash
scripts/build_app.sh
```

The first build takes a few minutes. The app is left in `dist/BlockPixel.app`. There are no other dependencies.

To open it:

```bash
open dist/BlockPixel.app
```

To install it, drag it to your Applications folder. To open `.bbmodel` files with it when you double-click them, turn on
*Settings › General › Open .bbmodel files with BlockPixel* and accept the question from macOS.

There are no prebuilt downloads yet. The app is signed only for local use (ad hoc), so a copy moved to another Mac will be
stopped by Gatekeeper.

### Debug build

It compiles much faster and is the one to use while developing:

```bash
scripts/build_app.sh debug
```

### Tests

The tests are inside the program. `BLOCKPIXEL_HOME` points to a scratch folder, so your real settings are not touched:

```bash
swift build
```

```bash
BLOCKPIXEL_HOME=/tmp/blockpixel-tests .build/debug/BlockPixel --selftest
```

```bash
BLOCKPIXEL_HOME=/tmp/blockpixel-tests .build/debug/BlockPixel --uitest
```

`--selftest` checks the logic. `--uitest` drives real windows, invisible, with mouse and keyboard events; avoid holding
modifier keys such as Shift while it runs.

## Getting around

| 3D view | Mouse | Trackpad |
|---|---|---|
| Orbit | Middle button | Two fingers |
| Pan | ⇧ + middle button | ⇧ + two fingers |
| Zoom | Wheel | Pinch, or ⌘ + two fingers |
| Fly | Hold the right button + W A S D Q E | |
| Frame the selection | F | F |
| Front, side, top | 1, 3, 7 on the numeric keypad (⌥ for the opposite side) | |

Settings › Controls has presets for Blockbench, Blender and Maya, and can use ⌥ + click as the middle button.

| Edit | Key |
|---|---|
| Select objects, vertices, edges, faces | 1, 2, 3, 4 |
| Move, resize, rotate | V, S, R |
| Extrude, inset, loop cut, knife | E, N, C, K |
| Add a cube | ⌃N |

| Paint | Key |
|---|---|
| Pencil, eraser, fill, color picker | B, E, G, I |
| Select, lasso, polygonal lasso, magic wand | M, Q, ⇧Q, W |
| Flip the selection | ⇧H, ⇧V |
| Switch between model, texture and both | Tab |

⇧⌘P finds any command by name. ⌘E or ⌃E exports.

With vertices, edges or faces selected, **Position** and **Size** in the panel belong to that selection. In Global axes, two
edges with the same number are aligned even if they belong to different elements, and a size of 0 lines up everything
selected on that axis.

## Compatibility with Blockbench

| | |
|---|---|
| Based on | Blockbench 5.2.4 |
| Model type | Generic Model |
| Opens | `.bbmodel` files from older versions, up to format version 5.0 |
| Saves | `.bbmodel` format version 5.0, which Blockbench 5.2.4 opens |
| Newer files | Not opened. A message says which version the file uses |
| Compressed files | Not opened. Save them uncompressed from Blockbench |

A file made for another format, such as a Minecraft block, may open, but BlockPixel saves it as a Generic Model and what is
specific to that format is lost. Work on a copy.

## Limits

- Blockbench plugins don't work: they are written in JavaScript.
- Not available yet: color themes, preview scenes, timelapse recording and animation folders.
- Exports have been checked in Blender, and glTF and FBX in Godot too. Unity and Unreal have not been tested.
- Keep a copy of your important models. This is a young program.

## Languages

The app starts in your Mac's language, and you can change it in *Settings › General*. The translations have not been
reviewed by native speakers, so corrections are very welcome: each language is a single file. See
[CONTRIBUTING](CONTRIBUTING.md#translations).

## Contributing

Bug reports, ideas and pull requests are welcome. [CONTRIBUTING](CONTRIBUTING.md) explains how the code is organized and
how to test your changes.

## License and credits

BlockPixel is free software under the [GNU General Public License v3.0 or later](LICENSE).

It is a derivative work of [Blockbench](https://github.com/JannisX11/blockbench), by JannisX11 and contributors: parts of its
code are ported from it, and it includes its translations. BlockPixel is an independent project, not affiliated with
Blockbench. See [NOTICE](NOTICE.md) for all the credits.
