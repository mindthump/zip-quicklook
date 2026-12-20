// PreviewProvider.swift
// Data-based Quick Look preview: returns an HTML table of contents for an archive.

import Foundation
import QuickLookUI
import UniformTypeIdentifiers

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let name = url.lastPathComponent
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64($0) }

        let html: String
        do {
            let archive = try ArchiveListing(contentsOf: url)
            html = TOCRenderer.html(archive, archiveName: name, archiveBytes: size)
        } catch {
            html = TOCRenderer.errorHTML(String(describing: error), archiveName: name)
        }

        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 820, height: 620)) { reply in
            reply.stringEncoding = .utf8
            reply.title = name
            return Data(html.utf8)
        }
    }
}
