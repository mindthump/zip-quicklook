# Zip Quick Look

See what's inside an archive without opening it. Zip Quick Look is a Quick Look extension for macOS: select a zip, 7z or tar file in Finder, press Space, and its table of contents appears, with the size, date, time and name of every entry. It's `unzip -l` for the space bar. Nothing is extracted to disk.

## Features

- Lists the common archive formats, and shows the unpacked size of single compressed files.
- Summarizes each archive at the top: format, number of files and folders, unpacked and archive sizes, space saved, and the zip comment if there is one.
- Shows folders in bold, marks encrypted entries with 🔒, and dims macOS clutter (`__MACOSX/`, `.DS_Store` and `._` files).
- Shows the compression method and compressed size, where the format records them, when you hover over a row.
- Opens zip and 7z archives quickly, however large their contents, because it reads only the index.
- Treats every archive as untrusted. Damaged files get a clear message or a partial listing, and the tests include thousands of deliberately corrupted archives.
- Follows light and dark mode.
- Runs in the macOS sandbox, uses only public Apple APIs, and contains no third-party code.

### Supported formats

| Format | Extensions | Details |
| --- | --- | --- |
| Zip | `.zip` | ZIP64, self-extracting archives renamed to `.zip`, UTF-8 and code page 437 names |
| 7z | `.7z` | All compression methods, since only the index is unpacked |
| Tar | `.tar` | ustar, GNU and pax headers, long names, sparse files |
| Compressed tar | `.tar.gz`, `.tgz`, `.tar.bz2`, `.tbz2`, `.tbz`, `.tar.xz`, `.txz` | Same as tar |
| Single file | `.gz`, `.bz2`, `.xz` | One row; gzip also shows the original name and date if recorded |

## Requirements

- macOS 14 or later.
- Intel or Apple silicon.

Building from source also needs:

- Xcode. You don't need an Apple Developer account.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), to generate the Xcode project. If it isn't on your `PATH`, `build.sh` downloads it into `~/.local`.

## Installation

### Download

- Download the latest `ZipQuickLook` zip from the [Releases page](https://github.com/mindthump/zip-quicklook/releases). If there isn't one yet, build from source instead.
- Unzip it and move `ZipQuickLook.app` to your Applications folder.
- Open the app once. This registers the extension, and you can then quit it.
- In System Settings › General › Login Items & Extensions › Quick Look, make sure Zip Preview is on.

Releases run on both Intel and Apple silicon Macs, and are signed and notarized.

### Build from source

In the repository folder, run:

```sh
./build.sh
```

The script builds the app, copies it to `~/Applications/ZipQuickLook.app`, and registers and enables the extension. To update, pull the latest source and run it again.

If previews don't appear straight away:

- Open `~/Applications/ZipQuickLook.app` once.
- In System Settings › General › Login Items & Extensions › Quick Look, make sure Zip Preview is on.

## Usage

Select an archive in Finder and press Space.

To open a preview from Terminal:

```sh
qlmanage -p archive.zip
```

Use plain `-p`. Adding `-o`, which saves the preview to a folder, has crashed Apple's `qlmanage` with this extension.

## Troubleshooting

Check that the extension is registered. A `+` at the start of the line means it's enabled:

```sh
pluginkit -mv -p com.apple.quicklook.preview | grep -i zipquicklook
```

Reset Quick Look if it keeps showing an old preview or a generic icon:

```sh
qlmanage -r
qlmanage -r cache
```

If another app's preview appears instead, turn off that app's Quick Look extension in System Settings.

## Limitations

- Compressed tar files have no index, so they are unpacked in memory to be listed. That stops after 2 GB or 5 seconds, and the preview says the list is partial.
- Single compressed files are measured the same way. Past the limit, the size shown for `.bz2` and `.xz` is only a minimum, and the size shown for `.gz` is wrong for files of 4 GB or more.
- The preview shows the first 20,000 entries. At most 200,000 are read, and the totals cover only those.
- 7z archives with encrypted file names can't be listed; the preview says so. Archives that encrypt only the contents are listed normally.
- Split archives, such as `.7z.001` or multi-part zips, aren't supported.
- Links in tar files are listed without their targets.
- Zip names that aren't UTF-8 are read as code page 437, the format's original encoding. Names stored in other legacy encodings, such as Shift JIS, will look wrong.
- Builds made with `build.sh` are signed ad hoc, for use on the Mac that made them.

## Development

### Project layout

| Path | Contents |
| --- | --- |
| `Shared/ArchiveListing.swift` | The model every parser produces, and the choice of parser |
| `Shared/ZipDirectory.swift` | Zip parser |
| `Shared/Tar.swift` | Tar parser |
| `Shared/Compression.swift` | gzip, bzip2 and xz decompression |
| `Shared/SevenZip.swift` | 7z parser |
| `Shared/LZMA.swift` | Decoder for compressed 7z indexes |
| `Shared/TOCRenderer.swift` | HTML for the preview, plain text for `ziptoc` |
| `PreviewExtension/` | The Quick Look extension |
| `App/` | The small app that carries the extension |
| `Modules/CBzip2/` | Lets Swift import the SDK's `bzlib.h` |
| `Tools/ziptoc/` | Command-line version, for testing |
| `Tests/` | Fixtures, and the comparison and corruption scripts |
| `project.yml` | XcodeGen spec; `ZipQuickLook.xcodeproj` is generated from it |

To work in Xcode, run `xcodegen generate` and open `ZipQuickLook.xcodeproj`. Change project settings in `project.yml`, because the generated project is overwritten by each build.

### Tests

```sh
./test.sh
```

This needs only the Xcode Command Line Tools. It compares listings with `unzip`, macOS `tar`, Python's `tarfile` and, if it's installed, `7zz`, then checks that damaged archives don't cause a crash.

It also builds `ziptoc`, which uses the same parsers as the extension:

```sh
build/test/ziptoc archive.7z
build/test/ziptoc --html archive.7z > preview.html
```

`Tests/make-fixtures.sh` rebuilds the tar, 7z and single-file fixtures, and needs `7zz`. The zip fixtures are kept as they are.

### Releasing

`release.sh` builds a universal app, signs it with a Developer ID, has Apple notarize it, and writes `dist/ZipQuickLook-<version>.zip`. It prints the file's SHA-256 and doesn't upload anything.

It needs a paid Apple Developer account and, once per Mac:

- A Developer ID Application certificate. Create it in Xcode › Settings › Accounts › Manage Certificates.
- An app-specific password from [account.apple.com](https://account.apple.com), saved in the keychain. This command asks for the password:

```sh
xcrun notarytool store-credentials zip-quicklook --apple-id <your Apple ID> --team-id <your team ID>
```

For each release, raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, then run:

```sh
./test.sh && ./release.sh
```

## Uninstalling

These commands are for a copy in `~/Applications`, where `build.sh` puts it. Change the path if yours is elsewhere.

```sh
pluginkit -r ~/Applications/ZipQuickLook.app/Contents/PlugIns/ZipPreview.appex
rm -rf ~/Applications/ZipQuickLook.app
qlmanage -r
```

If `build.sh` installed XcodeGen and you no longer want it, also delete `~/.local/share/xcodegen` and `~/.local/bin/xcodegen`.

## License

[MIT](LICENSE)
