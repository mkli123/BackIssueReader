import AppKit

/// Finds and launches YACReader.app. A protocol so tests can stand in for NSWorkspace.
@MainActor
protocol AppOpening {
    func applicationURL(bundleIdentifier: String) -> URL?
    func open(_ url: URL, withApplicationAt application: URL) async throws
}

struct WorkspaceOpener: AppOpening {
    func applicationURL(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    func open(_ url: URL, withApplicationAt application: URL) async throws {
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Hands a comic to YACReader.app on this Mac. The server has no whole-file download, so every page is
/// fetched (through the shared page cache) and written into a .cbz, which YACReader opens.
/// YACReader keeps its own bookmarks for such files, so pages read there never reach the server.
@MainActor
final class YACReaderHandoff: ObservableObject {
    static let bundleIdentifier = "com.yacreader.YACReader"

    struct Job: Equatable {
        let title: String
        var done: Int
        var total: Int
    }

    @Published private(set) var job: Job?
    @Published var errorMessage: String?

    let repository: PageRepository
    let exportRoot: URL
    private let opener: any AppOpening
    private var task: Task<Void, Never>?
    private var currentRun: UUID?

    init(repository: PageRepository = .shared, exportRoot: URL = YACReaderHandoff.defaultExportRoot,
         opener: any AppOpening = WorkspaceOpener()) {
        self.repository = repository
        self.exportRoot = exportRoot
        self.opener = opener
    }

    /// ~/Downloads/BackIssueReader. In the sandbox the Downloads URL is a symlink inside the container;
    /// YACReader is handed the real path.
    nonisolated static var defaultExportRoot: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return downloads.resolvingSymlinksInPath().appending(path: "BackIssueReader", directoryHint: .isDirectory)
    }

    var isYACReaderInstalled: Bool { opener.applicationURL(bundleIdentifier: Self.bundleIdentifier) != nil }

    /// Starts preparing and opening `comic`, replacing any handoff still in progress.
    func open(_ comic: YACComic, client: any YACReaderServing) {
        task?.cancel()
        task = Task { await run(comic, client: client) }
    }

    /// Runs one handoff to completion; `open` wraps this in a task.
    func run(_ comic: YACComic, client: any YACReaderServing) async {
        errorMessage = nil
        guard let app = opener.applicationURL(bundleIdentifier: Self.bundleIdentifier) else {
            errorMessage = "YACReader isn't installed. Get it from yacreader.com, then try again."
            return
        }
        let runID = UUID()
        currentRun = runID
        job = Job(title: comic.displayTitle, done: 0, total: max(comic.numPages, 0))
        defer { if currentRun == runID { job = nil; currentRun = nil } }
        do {
            let folder = try await prepare(comic, client: client)
            try Task.checkCancellation()
            try await opener.open(folder, withApplicationAt: app)
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            errorMessage = "Couldn't open “\(comic.displayTitle)” in YACReader. \(error.yacReaderDisplayMessage)"
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        currentRun = nil
        job = nil
    }

    func showInFinder() {
        try? FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([exportRoot])
    }

    func removeAllCopies() {
        cancel()
        do {
            if FileManager.default.fileExists(atPath: exportRoot.path) {
                try FileManager.default.removeItem(at: exportRoot)
            }
        } catch {
            errorMessage = "Couldn't delete the YACReader copies: \(error.localizedDescription)"
        }
    }

    /// The comic's file, `<root>/<library>-<comic>/<title>.cbz`. The folder keeps IDs unique;
    /// the file name is what YACReader shows. YACReader only opens files (cbz, cbr, zip, rar, pdf), not folders.
    func file(for comic: YACComic) -> URL {
        exportRoot
            .appending(path: "\(Self.safeName(comic.libraryID.rawValue))-\(Self.safeName(comic.id.rawValue))", directoryHint: .isDirectory)
            .appending(path: Self.safeName(Self.baseName(for: comic)) + ".cbz")
    }

    /// The title, or the file name without its extension, so "Issue.cbz" doesn't become "Issue.cbz.cbz".
    nonisolated static func baseName(for comic: YACComic) -> String {
        let title = comic.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { return title }
        let name = comic.fileName as NSString
        return ["cbz", "cbr", "cb7", "cbt", "zip", "rar", "7z", "tar", "pdf"].contains(name.pathExtension.lowercased())
            ? name.deletingPathExtension : comic.fileName
    }

    private func prepare(_ comic: YACComic, client: any YACReaderServing) async throws -> URL {
        let fileManager = FileManager.default
        let file = file(for: comic)
        // The .cbz only appears once complete (it is renamed into place), so an existing one is reused as is.
        if fileManager.fileExists(atPath: file.path) {
            job?.done = job?.total ?? 0
            return file
        }

        var info = try await client.openRemoteComic(libraryID: comic.libraryID, comicID: comic.id)
        let total = info.numPages.flatMap { $0 > 0 ? $0 : nil } ?? comic.numPages
        guard total > 0 else { throw YACReaderClientError.invalidResponse }
        job?.total = total

        let folder = file.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appending(path: ".partial-\(UUID().uuidString).cbz")
        var moved = false
        defer { if !moved { try? fileManager.removeItem(at: staging) } }
        var archive = try CBZWriter(url: staging)

        let comicKey = ComicCacheKey(client: client, comic: comic)
        let width = max(3, String(total).count)
        for page in 0..<total {
            try Task.checkCancellation()
            let data = try await pageData(PageCacheKey(comic: comicKey, page: page), client: client, comic: comic, info: &info)
            let number = String(page + 1)
            let name = String(repeating: "0", count: width - number.count) + number + "." + Self.fileExtension(for: data)
            try archive.add(name: name, data: data)
            job?.done = page + 1
        }
        try archive.finish()
        try Task.checkCancellation()
        if fileManager.fileExists(atPath: file.path) { try fileManager.removeItem(at: file) }
        try fileManager.moveItem(at: staging, to: file)
        moved = true
        return file
    }

    /// The server serves pages only for the comic last opened with this session ID, so reading another comic
    /// in the built-in reader meanwhile returns 424. Reopen and retry a few times.
    private func pageData(_ key: PageCacheKey, client: any YACReaderServing, comic: YACComic,
                          info: inout RemoteComicInfo) async throws -> Data {
        var reopens = 0
        while true {
            do {
                return try await repository.data(for: key, client: client)
            } catch YACReaderClientError.httpStatus(424, _) where reopens < 3 {
                reopens += 1
                info = try await client.openRemoteComic(libraryID: comic.libraryID, comicID: comic.id)
            }
        }
    }

    nonisolated static func safeName(_ name: String) -> String {
        let cleaned = name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return trimmed.isEmpty ? "Comic" : String(trimmed.prefix(120))
    }

    nonisolated static func fileExtension(for data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        func starts(_ prefix: [UInt8]) -> Bool { bytes.starts(with: prefix) }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if starts([0x47, 0x49, 0x46]) { return "gif" }
        if starts([0x52, 0x49, 0x46, 0x46]), bytes.count >= 12, Array(bytes[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if starts([0x42, 0x4D]) { return "bmp" }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "tif" }
        return "jpg"
    }
}

/// Writes an uncompressed ("stored") zip, which is all a .cbz needs: comic pages are already compressed images.
/// Pages stream to disk one at a time. Limited to 4 GB and 65,535 pages (no zip64).
struct CBZWriter {
    private struct Entry {
        let name: Data
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
    }

    private let handle: FileHandle
    private var entries: [Entry] = []
    private var offset: UInt64 = 0

    init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        handle = try FileHandle(forWritingTo: url)
    }

    mutating func add(name: String, data: Data) throws {
        let nameData = Data(name.utf8)
        guard data.count < UInt32.max, offset + UInt64(data.count) + 30 + UInt64(nameData.count) < UInt64(UInt32.max),
              entries.count < Int(UInt16.max) else { throw CocoaError(.fileWriteVolumeReadOnly) }
        let entry = Entry(name: nameData, crc: Self.crc32(data), size: UInt32(data.count), offset: UInt32(offset))
        var header = Data()
        header.append(le32: 0x0403_4B50)
        header.append(le16: 20)          // version needed
        header.append(le16: 0x0800)      // flags: UTF-8 names
        header.append(le16: 0)           // stored
        header.append(le16: 0)           // time
        header.append(le16: 0x21)        // date: 1980-01-01
        header.append(le32: entry.crc)
        header.append(le32: entry.size)
        header.append(le32: entry.size)
        header.append(le16: UInt16(nameData.count))
        header.append(le16: 0)           // extra length
        header.append(nameData)
        try handle.write(contentsOf: header)
        try handle.write(contentsOf: data)
        offset += UInt64(header.count + data.count)
        entries.append(entry)
    }

    mutating func finish() throws {
        let directoryOffset = offset
        var directory = Data()
        for entry in entries {
            directory.append(le32: 0x0201_4B50)
            directory.append(le16: 20)   // version made by
            directory.append(le16: 20)   // version needed
            directory.append(le16: 0x0800)
            directory.append(le16: 0)
            directory.append(le16: 0)
            directory.append(le16: 0x21)
            directory.append(le32: entry.crc)
            directory.append(le32: entry.size)
            directory.append(le32: entry.size)
            directory.append(le16: UInt16(entry.name.count))
            directory.append(le16: 0)    // extra
            directory.append(le16: 0)    // comment
            directory.append(le16: 0)    // disk
            directory.append(le16: 0)    // internal attributes
            directory.append(le32: 0)    // external attributes
            directory.append(le32: entry.offset)
            directory.append(entry.name)
        }
        guard directoryOffset + UInt64(directory.count) < UInt64(UInt32.max) else { throw CocoaError(.fileWriteVolumeReadOnly) }
        var end = Data()
        end.append(le32: 0x0605_4B50)
        end.append(le16: 0)
        end.append(le16: 0)
        end.append(le16: UInt16(entries.count))
        end.append(le16: UInt16(entries.count))
        end.append(le32: UInt32(directory.count))
        end.append(le32: UInt32(directoryOffset))
        end.append(le16: 0)
        try handle.write(contentsOf: directory + end)
        try handle.close()
    }

    private static let crcTable: [UInt32] = (0..<256).map { value -> UInt32 in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
        return crc
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func append(le16 value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
