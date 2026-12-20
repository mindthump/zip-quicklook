# Zip Quick Look

A Quick Look preview extension for `.zip` files. Press Space on a zip in Finder and you get its table of contents, laid out like `unzip -l`: length, date, time and name for every entry, with totals at the foot. Nothing is decompressed; only the archive's central directory is read, so even very large archives preview instantly.

- Folders are shown in bold, `__MACOSX/` and `.DS_Store` clutter is dimmed, and encrypted entries carry a 🔒.
- Hover a row to see its compression method and compressed size.
- The header shows file and folder counts, total uncompressed size, archive size, space saved, and the archive comment if there is one.
- Handles ZIP64, self-extracting archives with a stub in front, UTF-8 and code page 437 file names, and the Info-ZIP Unicode path field.
- Follows light and dark mode.

## Requirements

- macOS 14 or later.
- Xcode, for the build. No Apple Developer account is needed: the app is signed ad hoc to run on this Mac.
- XcodeGen. `build.sh` installs it into `~/.local` if it isn't already on your `PATH`.

## Build and install

```sh
./test.sh    # parser vs. unzip -l on the fixtures (Command Line Tools are enough)
./build.sh   # build, copy to ~/Applications, register the extension
```

Then select a zip in Finder and press Space, or run `qlmanage -p archive.zip`.

If no preview appears:

- Open `~/Applications/ZipQuickLook.app` once; launching it registers the extension.
- Check System Settings › General › Login Items & Extensions › Quick Look, and make sure Zip Preview is on.
- Run `pluginkit -mv -p com.apple.quicklook.preview | grep -i zip` to see whether it is registered.
- Run `qlmanage -r` to reset Quick Look.

## Layout

| Path | What it is |
| --- | --- |
| `Shared/ZipDirectory.swift` | Central-directory parser |
| `Shared/TOCRenderer.swift` | HTML for the preview, plain text for `ziptoc` |
| `PreviewExtension/` | The Quick Look extension (`QLPreviewProvider` returning HTML) |
| `App/` | Minimal host app that carries the extension |
| `Tools/ziptoc/` | Command-line front end, used by `test.sh` |
| `project.yml` | XcodeGen spec; `ZipQuickLook.xcodeproj` is generated from it |

To work in Xcode, run `xcodegen generate` and open `ZipQuickLook.xcodeproj`.

## Uninstall

```sh
pluginkit -r ~/Applications/ZipQuickLook.app/Contents/PlugIns/ZipPreview.appex
rm -rf ~/Applications/ZipQuickLook.app
qlmanage -r
```
