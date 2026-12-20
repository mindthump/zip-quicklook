// ziptoc: command-line front end to the same parser, for testing against unzip, tar and 7zz.
//   ziptoc archive          -> unzip -l style text
//   ziptoc --html archive   -> the HTML the Quick Look preview shows

import Foundation

var args = Array(CommandLine.arguments.dropFirst())
let wantHTML = args.first == "--html"
if wantHTML { args.removeFirst() }
guard !args.isEmpty else {
    FileHandle.standardError.write(Data("usage: ziptoc [--html] archive ...\n".utf8))
    exit(2)
}

var status: Int32 = 0
for path in args {
    let url = URL(fileURLWithPath: path)
    do {
        let archive = try ArchiveListing(contentsOf: url)
        if wantHTML {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64($0) }
            print(TOCRenderer.html(archive, archiveName: url.lastPathComponent, archiveBytes: size))
        } else {
            print(TOCRenderer.text(archive, archiveName: path), terminator: "")
        }
    } catch {
        FileHandle.standardError.write(Data("ziptoc: \(path): \(error)\n".utf8))
        status = 1
    }
}
exit(status)
