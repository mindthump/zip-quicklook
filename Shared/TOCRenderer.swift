// TOCRenderer.swift
// Turns an ArchiveListing into the unzip -l style listing, as HTML (for Quick Look) or plain text.

import Foundation

enum TOCRenderer {
    /// Rows shown in the preview; very large archives are cut off with a note.
    static let rowLimit = 20_000

    // MARK: Plain text, laid out like `unzip -l` (used by the ziptoc test tool)

    static func text(_ archive: ArchiveListing, archiveName: String) -> String {
        var out = "Archive:  \(archiveName)\n"
        if !archive.comment.isEmpty { out += archive.comment + "\n" }
        out += "  Length      Date    Time    Name\n"
        out += "---------  ---------- -----   ----\n"
        for e in archive.entries {
            out += pad(String(e.size), 9) + "  \(e.modified?.dateString ?? pad("", 10)) \(e.modified?.timeString ?? pad("", 5))   \(e.name)\n"
        }
        out += "---------                     -------\n"
        let n = archive.entries.count
        out += pad(String(archive.totalSize), 9) + "                     \(n) file\(n == 1 ? "" : "s")\n"
        return out
    }

    // MARK: HTML for the Quick Look preview

    static func html(_ archive: ArchiveListing, archiveName: String, archiveBytes: UInt64?) -> String {
        let fileCount = archive.entries.filter { !$0.isDirectory }.count
        let folderCount = archive.entries.count - fileCount
        let encrypted = archive.entries.contains { $0.isEncrypted }

        var summary = "\(archive.format) · \(grouped(fileCount)) file\(fileCount == 1 ? "" : "s")"
        if folderCount > 0 { summary += ", \(grouped(folderCount)) folder\(folderCount == 1 ? "" : "s")" }
        summary += " · \(byteString(archive.totalSize)) uncompressed"
        if let archiveBytes { summary += " · \(byteString(archiveBytes)) archive" }
        // Entries in solid or streamed archives have no compressed size of their own; use the whole file's.
        let compressed = archive.entries.reduce(UInt64?(0)) { sum, e in e.compressedSize.flatMap { c in sum.map { $0 &+ c } } }
        if archive.note == nil, archive.totalSize > 0, let packed = compressed ?? archiveBytes {
            let saved = 100.0 * (1.0 - Double(packed) / Double(archive.totalSize))
            if saved >= 1 { summary += String(format: " · %.0f%% saved", saved) }
        }
        if encrypted { summary += " · 🔒 encrypted entries" }

        var rows = ""
        rows.reserveCapacity(min(archive.entries.count, rowLimit) * 160)
        for e in archive.entries.prefix(rowLimit) {
            var classes: [String] = []
            if e.isDirectory { classes.append("dir") }
            if e.name.hasPrefix("__MACOSX/") || e.name.hasSuffix(".DS_Store") || isAppleDouble(e.name) { classes.append("junk") }
            let cls = classes.isEmpty ? "" : " class=\"\(classes.joined(separator: " "))\""
            let lock = e.isEncrypted ? "🔒 " : ""
            let length = e.isDirectory ? "" : String(e.size)
            let tip = [e.method, e.compressedSize.map { "\($0) bytes compressed" }].compactMap { $0 }.joined(separator: ", ")
            rows += "<tr\(cls) title=\"\(escape(tip))\"><td class=\"num\">\(length)</td>"
            rows += "<td>\(e.modified?.dateString ?? "")</td><td>\(e.modified?.timeString ?? "")</td>"
            rows += "<td class=\"name\">\(lock)\(escape(e.name))</td></tr>\n"
        }
        if archive.entries.count > rowLimit {
            rows += "<tr class=\"more\"><td colspan=\"4\">… and \(grouped(archive.entries.count - rowLimit)) more entries</td></tr>\n"
        }
        if let note = archive.note {
            rows += "<tr class=\"more\"><td colspan=\"4\">\(escape(note))</td></tr>\n"
        }

        let commentBlock = archive.comment.isEmpty ? "" : "<pre class=\"comment\">\(escape(archive.comment))</pre>"
        let n = archive.entries.count

        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <style>\(css)</style></head>
        <body>
        <header><h1>\(escape(archiveName))</h1><p>\(summary)</p>\(commentBlock)</header>
        <table>
        <thead><tr><th class="num">Length</th><th>Date</th><th>Time</th><th>Name</th></tr></thead>
        <tbody>
        \(rows)</tbody>
        <tfoot><tr><td class="num">\(archive.totalSize)</td><td></td><td></td><td>\(grouped(n)) entr\(n == 1 ? "y" : "ies")</td></tr></tfoot>
        </table>
        </body></html>
        """
    }

    static func errorHTML(_ message: String, archiveName: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(css)</style></head>
        <body><header><h1>\(escape(archiveName))</h1><p class="error">\(escape(message))</p></header></body></html>
        """
    }

    // MARK: Helpers

    private static let css = """
    :root { color-scheme: light dark; }
    body { margin: 0; font: 12px ui-monospace, Menlo, monospace; }
    header { position: sticky; top: 0; padding: 10px 14px 8px; background: Canvas;
             border-bottom: 1px solid color-mix(in srgb, CanvasText 20%, transparent); }
    h1 { margin: 0 0 3px; font: 600 14px -apple-system, sans-serif; word-break: break-all; }
    header p { margin: 0; font: 12px -apple-system, sans-serif; opacity: .7; }
    .comment { margin: 6px 0 0; white-space: pre-wrap; opacity: .8; }
    .error { color: #c33; opacity: 1; }
    table { border-collapse: collapse; width: 100%; }
    th, td { padding: 1px 10px; text-align: left; white-space: nowrap; }
    th { font-weight: 600; border-bottom: 1px solid color-mix(in srgb, CanvasText 25%, transparent); }
    td.name { white-space: pre; }
    .num { text-align: right; }
    tbody tr:nth-child(even) { background: color-mix(in srgb, CanvasText 5%, transparent); }
    tr.dir td.name { font-weight: 600; }
    tr.junk { opacity: .45; }
    tr.more td { font-style: italic; opacity: .7; padding-top: 6px; }
    tfoot td { border-top: 1px solid color-mix(in srgb, CanvasText 25%, transparent); font-weight: 600; }
    """

    /// "._name" files, which macOS tar adds to hold extended attributes.
    private static func isAppleDouble(_ path: String) -> Bool {
        path.split(separator: "/").last?.hasPrefix("._") ?? false
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : String(repeating: " ", count: width - s.count) + s
    }

    private static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    private static func byteString(_ n: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file)
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(c)
            }
        }
        return out
    }
}
