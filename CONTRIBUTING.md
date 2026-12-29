# Contributing to BlockPixel

Thank you for your interest. Issues and pull requests are welcome in English or Spanish.

## Reporting a problem

Open an issue with the steps to reproduce it, your macOS version and, if you can, a small `.bbmodel` that shows it. If the
problem also happens in Blockbench, please say so: it helps to tell a bug from inherited behaviour.

## Setting up

Follow [Build](README.md#build) in the README. For everyday work use the debug build:

```bash
scripts/build_app.sh debug
```

Set `BLOCKPIXEL_HOME` to a scratch folder to run the app with separate settings, recent files and clipboard:

```bash
BLOCKPIXEL_HOME=/tmp/blockpixel-dev dist/BlockPixel.app/Contents/MacOS/BlockPixel
```

## How the code is organized

```
Sources/BlockPixel/
  Core/          Project data, .bbmodel, images, math
  Modeling/      Operations on elements and meshes
  UV/            Unwrapping, packing and editing UVs
  Paint/         Brushes, inks, pixel selection, image adjustments, palettes
  Animation/     Poses, inverse kinematics, timeline
  Export/        glTF, FBX, OBJ, STL, Collada and OBJ import
  Render/        Shaders, camera and drawing with Metal
  Viewport/      3D view and gizmos
  Canvas/        2D editor for textures and UVs
  Panels/, App/  Interface, commands, settings, shortcuts and files
Resources/lang/  Translations
scripts/         Building, translations and the icon
```

A few ideas that explain most of it:

- The whole project is a value with copy-on-write. The undo history stores complete states and shares what didn't change,
  so there are no "undo" functions to write.
- Every command is an `Action`, registered in `App/Actions.swift` and neighbouring files. Menus, shortcuts and the command
  finder are built from them.
- Changes go through `document.perform`, or `begin`, `update` and `commit` when they last as long as a drag.

Comments in the code are in Spanish. New ones can be in English or Spanish.

## Testing

```bash
swift build
```

```bash
BLOCKPIXEL_HOME=/tmp/blockpixel-tests .build/debug/BlockPixel --selftest
```

```bash
BLOCKPIXEL_HOME=/tmp/blockpixel-tests .build/debug/BlockPixel --uitest
```

`--uitest` accepts group names, to run only some of them:

```bash
BLOCKPIXEL_HOME=/tmp/blockpixel-tests .build/debug/BlockPixel --uitest "Cuchillo" "Editor UV"
```

Please add a test for what you fix or add. The logic is tested in `SelfTest.swift` and in the `*Tests.swift` files next to
each part. The interface is tested in the `UITest*.swift` files, which send real mouse and keyboard events to a window.

`--bench` measures performance with a large model.

## Translations

- `Resources/lang/blockpixel_<language>.json` has this project's texts, with the English text as the key. This is where
  translations are fixed.
- `Resources/lang/<language>.json` are Blockbench's files. Don't edit them: to replace one of their texts, add its key (for
  example `action.move_up`) to the `blockpixel_` file.

In the code, each text is written in Spanish and English: `tr("Cortar", "Cut")`. After adding or changing one, run:

```bash
scripts/lang.py
```

It updates the list in `blockpixel_en.json` and reports what is missing in each language. `scripts/lang.py --check` fails if
something is incomplete. If you can't translate a new text into every language, say so in the pull request.

To see the app in another language without changing its settings, set `BLOCKPIXEL_LANG`, for example `BLOCKPIXEL_LANG=ja`.

## Pull requests

- One topic per pull request, with a short explanation of what changes for the person using the app.
- Say how you tested it. Screenshots help when the interface changes.
- Don't commit personal files or paths, or models and textures you don't have the right to share.

By contributing, you agree that your work is distributed under the [GPL-3.0-or-later](LICENSE), like the rest of the
project.
