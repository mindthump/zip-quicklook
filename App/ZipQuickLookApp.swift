// ZipQuickLookApp.swift
// Host app. Its only job is to carry the Quick Look extension; launching it once registers the extension.

import SwiftUI

@main
struct ZipQuickLookApp: App {
    var body: some Scene {
        WindowGroup("Zip Quick Look") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Zip Quick Look is installed.").font(.headline)
                Text("Select a zip, 7z, tar, gz, bz2 or xz file in Finder and press Space to see its table of contents.")
                Text("If the preview doesn't appear, check System Settings › General › Login Items & Extensions › Quick Look.")
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(width: 460)
        }
        .windowResizability(.contentSize)
    }
}
