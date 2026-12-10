import Foundation

actor LocalComicStore {
    static let shared = LocalComicStore()

    private let rootURL: URL
    private var knownTotalSize: Int64?

    init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let supportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            self.rootURL = (supportURL ?? FileManager.default.temporaryDirectory)
                .appending(path: "BackIssueReader", directoryHint: .isDirectory)
                .appending(path: "Comics", directoryHint: .isDirectory)
        }
    }

    func pageData(serverKey: String, libraryID: FlexibleID, comicID: FlexibleID, page: Int) -> Data? {
        try? Data(contentsOf: pageURL(serverKey: serverKey, libraryID: libraryID, comicID: comicID, page: page))
    }

    func savePageData(_ data: Data, serverKey: String, libraryID: FlexibleID, comicID: FlexibleID, page: Int) throws {
        let url = pageURL(serverKey: serverKey, libraryID: libraryID, comicID: comicID, page: page)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let previousSize = fileSize(at: url)
        try data.write(to: url, options: [.atomic])
        if let size = knownTotalSize { knownTotalSize = size - previousSize + Int64(data.count) }
    }

    func cachedPageCount(serverKey: String, libraryID: FlexibleID, comicID: FlexibleID, pageCount: Int) -> Int {
        (0..<max(0, pageCount)).reduce(0) { count, page in
            FileManager.default.fileExists(atPath: pageURL(serverKey: serverKey, libraryID: libraryID, comicID: comicID, page: page).path) ? count + 1 : count
        }
    }

    func hasPage(serverKey: String, libraryID: FlexibleID, comicID: FlexibleID, page: Int) -> Bool {
        FileManager.default.fileExists(atPath: pageURL(serverKey: serverKey, libraryID: libraryID, comicID: comicID, page: page).path)
    }

    func removeComic(serverKey: String, libraryID: FlexibleID, comicID: FlexibleID) throws {
        let url = comicURL(serverKey: serverKey, libraryID: libraryID, comicID: comicID)
        if FileManager.default.fileExists(atPath: url.path) {
            let removedSize = folderSize(at: url)
            try FileManager.default.removeItem(at: url)
            if let size = knownTotalSize { knownTotalSize = max(0, size - removedSize) }
        }
    }

    func removeAll() throws {
        if FileManager.default.fileExists(atPath: rootURL.path) {
            try FileManager.default.removeItem(at: rootURL)
        }
        knownTotalSize = 0
    }

    func totalSize() -> Int64 {
        if let size = knownTotalSize { return size }
        let size = folderSize(at: rootURL)
        knownTotalSize = size
        return size
    }

    func formattedTotalSize() -> String {
        ByteCountFormatter.string(fromByteCount: totalSize(), countStyle: .file)
    }

    private func comicURL(serverKey: String, libraryID: FlexibleID, comicID: FlexibleID) -> URL {
        rootURL
            .appending(path: serverKey, directoryHint: .isDirectory)
            .appending(path: libraryID.rawValue.safePathComponent, directoryHint: .isDirectory)
            .appending(path: comicID.rawValue.safePathComponent, directoryHint: .isDirectory)
    }

    private func pageURL(serverKey: String, libraryID: FlexibleID, comicID: FlexibleID, page: Int) -> URL {
        comicURL(serverKey: serverKey, libraryID: libraryID, comicID: comicID)
            .appending(path: "\(page).page")
    }

    private func fileSize(at url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func folderSize(at url: URL) -> Int64 {
        guard
            let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
        else { return 0 }

        return enumerator.reduce(0) { total, item in
            guard let fileURL = item as? URL else { return total }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { return total }
            return total + Int64(values?.fileSize ?? 0)
        }
    }
}

private extension String {
    var safePathComponent: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(scalars)
    }
}
