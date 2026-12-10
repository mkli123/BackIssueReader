import AppKit
import Combine
import ImageIO

struct ComicCacheKey: Hashable, Sendable {
    let server: String
    let libraryID: FlexibleID
    let comicID: FlexibleID

    init(client: any YACReaderServing, comic: YACComic) {
        server = client.cacheNamespace
        libraryID = comic.libraryID
        comicID = comic.id
    }
}

struct PageCacheKey: Hashable, Sendable {
    let comic: ComicCacheKey
    let page: Int

    @MainActor var memoryKey: String {
        ImageCache.key("page", comic.server, comic.libraryID.rawValue, comic.comicID.rawValue, String(page))
    }
}

/// Owns shared requests and coordinates disk mutations across every reader window.
@MainActor
final class PageRepository: ObservableObject {
    static let shared = PageRepository()
    @Published private(set) var revision = 0
    @Published private(set) var storageError: String?
    @Published private(set) var isClearing = false

    let store: LocalComicStore
    let images: ImageCache
    private struct Pending {
        let id: UUID
        let task: Task<Data, Error>
        var waiters: Set<UUID>
    }
    private var pending: [PageCacheKey: Pending] = [:]
    private var active: [UUID: (key: PageCacheKey, task: Task<Data, Error>)] = [:]
    private var allGeneration = 0
    private var comicGenerations: [ComicCacheKey: Int] = [:]
    private var deleting: Set<ComicCacheKey> = []
    /// Last page read in this app session (counted from 1), so a reader reopened from a stale browser tile resumes there.
    /// Published so library tiles update their badges while a reader is open.
    @Published private(set) var progress: [ComicCacheKey: Int] = [:]

    init(store: LocalComicStore = .shared, images: ImageCache = .shared) {
        self.store = store
        self.images = images
    }

    func recordProgress(_ page: Int, for comic: ComicCacheKey) {
        guard progress[comic] != page else { return }
        progress[comic] = page
    }
    func knownProgress(for comic: ComicCacheKey) -> Int? { progress[comic] }
    func readingStatus(of comic: YACComic, client: any YACReaderServing) -> ReadingStatus {
        comic.readingStatus(sessionPage: progress[ComicCacheKey(client: client, comic: comic)])
    }

    func generation(for comic: ComicCacheKey) -> [Int] {
        [allGeneration, comicGenerations[comic, default: 0]]
    }

    func checkAccess(to comic: ComicCacheKey, generation: [Int]) throws {
        try Task.checkCancellation()
        guard !isClearing, !deleting.contains(comic), self.generation(for: comic) == generation else {
            throw CancellationError()
        }
    }

    func cachedImage(for key: PageCacheKey) async throws -> NSImage? {
        let generation = generation(for: key.comic)
        try checkAccess(to: key.comic, generation: generation)
        if let image = images.image(for: key.memoryKey) { return image }
        guard let data = await store.pageData(serverKey: key.comic.server, libraryID: key.comic.libraryID,
                                             comicID: key.comic.comicID, page: key.page) else { return nil }
        let valid = await Self.isImageData(data)
        try checkAccess(to: key.comic, generation: generation)
        guard valid, let image = NSImage(data: data) else { return nil }
        images.set(image, for: key.memoryKey)
        return image
    }

    func hasValidPage(_ key: PageCacheKey) async throws -> Bool {
        let generation = generation(for: key.comic)
        try checkAccess(to: key.comic, generation: generation)
        guard let data = await store.pageData(serverKey: key.comic.server, libraryID: key.comic.libraryID,
                                             comicID: key.comic.comicID, page: key.page) else { return false }
        let valid = await Self.isImageData(data)
        try checkAccess(to: key.comic, generation: generation)
        return valid
    }

    func image(for key: PageCacheKey, client: any YACReaderServing) async throws -> NSImage {
        if let image = try await cachedImage(for: key) { return image }
        let generation = generation(for: key.comic)
        let data = try await data(for: key, client: client)
        try checkAccess(to: key.comic, generation: generation)
        guard let image = NSImage(data: data) else { throw YACReaderClientError.imageDecodeFailed }
        images.set(image, for: key.memoryKey)
        return image
    }

    func data(for key: PageCacheKey, client: any YACReaderServing, retries: Int = 20) async throws -> Data {
        let generation = generation(for: key.comic)
        try checkAccess(to: key.comic, generation: generation)
        let waiter = UUID()
        if pending[key] == nil {
            let id = UUID()
            let task = Task {
                defer { self.active[id] = nil }
                if let data = await self.store.pageData(serverKey: key.comic.server, libraryID: key.comic.libraryID,
                                                       comicID: key.comic.comicID, page: key.page),
                   await Self.isImageData(data) {
                    try self.checkAccess(to: key.comic, generation: generation)
                    return data
                }
                let data = try await client.pageData(libraryID: key.comic.libraryID, comicID: key.comic.comicID,
                                                     page: key.page, retries: retries)
                guard await Self.isImageData(data) else { throw YACReaderClientError.imageDecodeFailed }
                try self.checkAccess(to: key.comic, generation: generation)
                do {
                    try await self.store.savePageData(data, serverKey: key.comic.server, libraryID: key.comic.libraryID,
                                                      comicID: key.comic.comicID, page: key.page)
                    self.storageError = nil
                    self.revision += 1
                } catch {
                    // A full disk should not prevent streaming a page. Explicit downloads verify the write.
                    self.storageError = "Could not save pages locally: \(error.localizedDescription)"
                }
                try self.checkAccess(to: key.comic, generation: generation)
                return data
            }
            pending[key] = Pending(id: id, task: task, waiters: [])
            active[id] = (key, task)
        }
        guard var request = pending[key] else { throw CancellationError() }
        request.waiters.insert(waiter)
        pending[key] = request
        let requestID = request.id
        defer { release(key, requestID: requestID, waiter: waiter) }
        return try await withTaskCancellationHandler {
            let data = try await request.task.value
            try checkAccess(to: key.comic, generation: generation)
            return data
        } onCancel: {
            Task { @MainActor in self.release(key, requestID: requestID, waiter: waiter) }
        }
    }

    private func release(_ key: PageCacheKey, requestID: UUID, waiter: UUID) {
        guard var request = pending[key], request.id == requestID else { return }
        request.waiters.remove(waiter)
        if request.waiters.isEmpty {
            request.task.cancel()
            pending[key] = nil
        } else {
            pending[key] = request
        }
    }

    func save(_ key: PageCacheKey, client: any YACReaderServing) async throws {
        let generation = generation(for: key.comic)
        let data = try await data(for: key, client: client)
        try checkAccess(to: key.comic, generation: generation)
        guard await store.pageData(serverKey: key.comic.server, libraryID: key.comic.libraryID,
                                   comicID: key.comic.comicID, page: key.page) == data else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func removeComic(_ comic: ComicCacheKey) async throws {
        guard !isClearing, !deleting.contains(comic) else { return }
        deleting.insert(comic)
        comicGenerations[comic, default: 0] += 1
        defer { deleting.remove(comic); revision += 1 }
        let requests = active.values.filter { $0.key.comic == comic }.map(\.task)
        for request in requests { request.cancel() }
        pending = pending.filter { $0.key.comic != comic }
        // Drain writers before deleting; even a transport that ignores cancellation cannot recreate files.
        for request in requests { _ = await request.result }
        images.removeAll()
        try await store.removeComic(serverKey: comic.server, libraryID: comic.libraryID, comicID: comic.comicID)
        storageError = nil
    }

    func removeAll() async throws {
        guard !isClearing else { return }
        isClearing = true
        allGeneration += 1
        defer { isClearing = false; revision += 1 }
        let requests = active.values.map(\.task)
        pending.removeAll()
        requests.forEach { $0.cancel() }
        for request in requests { _ = await request.result }
        images.removeAll()
        try await store.removeAll()
        storageError = nil
    }

    nonisolated private static func isImageData(_ data: Data) async -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}
