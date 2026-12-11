import SwiftUI

enum ReaderPageLayout: String, CaseIterable, Identifiable {
    case single, double
    var id: String { rawValue }
}

/// How pages pair up in a spread. Normally 1–2, 3–4…; shifted puts the cover alone and pairs 2–3, 4–5…
struct SpreadPairing: Equatable, Sendable {
    var layout: ReaderPageLayout
    var shifted = false

    func start(_ page: Int, count: Int) -> Int {
        let clamped = min(max(0, page), max(0, count - 1))
        guard layout == .double else { return clamped }
        if shifted { return clamped == 0 ? 0 : clamped - (clamped - 1) % 2 }
        return clamped - clamped % 2
    }

    func indexes(_ page: Int, count: Int) -> [Int] {
        let start = start(page, count: count)
        let length = layout == .single || shifted && start == 0 ? 1 : 2
        return Array(start..<min(start + length, count))
    }
}

enum ReaderFitMode: String, CaseIterable, Identifiable {
    case page, width
    var id: String { rawValue }
}

struct DisplayedReaderPage: Identifiable {
    let index: Int
    let image: NSImage
    var id: Int { index }
}

@MainActor
final class ReaderViewModel: ObservableObject {
    @Published var pageIndex: Int
    @Published var pageCount: Int
    @Published var pages: [DisplayedReaderPage] = []
    @Published var pageLayout: ReaderPageLayout {
        didSet {
            guard oldValue != pageLayout else { return }
            defaults.set(pageLayout.rawValue, forKey: "readerPageLayout")
            pageIndex = spreadStart(for: pageIndex)
            if !suppressPageLoading {
                layoutTask?.cancel()
                layoutTask = Task { await loadCurrentPages() }
            }
        }
    }
    /// Per comic: inserted or missing pages can put a comic's spreads off by one.
    @Published var spreadsShifted: Bool {
        didSet {
            guard oldValue != spreadsShifted else { return }
            if spreadsShifted { defaults.set(true, forKey: spreadShiftKey) } else { defaults.removeObject(forKey: spreadShiftKey) }
            pageIndex = spreadStart(for: pageIndex)
            if !suppressPageLoading, pageLayout == .double {
                layoutTask?.cancel()
                layoutTask = Task { await loadCurrentPages() }
            }
        }
    }
    @Published var mangaMode: Bool {
        didSet {
            defaults.set(mangaMode, forKey: "readerMangaMode")
            pages = orderedPages(pages)
        }
    }
    @Published var fitMode: ReaderFitMode {
        didSet { defaults.set(fitMode.rawValue, forKey: "readerFitMode") }
    }
    @Published var isLoading = false
    @Published var isDownloading = false
    @Published var downloadProgress = 0
    @Published var cachedPageCount = 0
    @Published var errorMessage: String?
    @Published var downloadMessage: String?
    @Published var localSizeText = "0 KB"

    let repository: PageRepository
    let comicKey: ComicCacheKey
    private let client: any YACReaderServing
    private let defaults: UserDefaults
    private let suppressPageLoading: Bool
    private let prefetchEnabled: Bool
    private var generation = 0
    private var loadTask: Task<Spread, Error>?
    private var layoutTask: Task<Void, Never>?
    private var prefetchTasks: [Task<Void, Never>] = []
    private var downloadTask: Task<Void, Error>?
    private var sessionTask: Task<RemoteComicInfo, Error>?
    private var sessionGeneration = 0
    private var remoteReady = false
    private let progressDelay: Duration
    private let serverResumeTimeout: Duration
    private var lastReportedPage: Int
    private var pendingProgressPage: Int?
    private var progressTask: Task<Void, Never>?

    private struct Spread {
        let pages: [DisplayedReaderPage]
        let index: Int
        let count: Int
    }

    init(client: any YACReaderServing, comic: YACComic, suppressPageLoading: Bool = false,
         repository: PageRepository = .shared, defaults: UserDefaults = .standard, prefetchEnabled: Bool = true,
         progressDelay: Duration = .seconds(1.5), serverResumeTimeout: Duration = .seconds(3)) {
        self.client = client
        let comicKey = ComicCacheKey(client: client, comic: comic)
        self.comicKey = comicKey
        self.repository = repository
        self.defaults = defaults
        self.suppressPageLoading = suppressPageLoading
        self.prefetchEnabled = prefetchEnabled
        self.progressDelay = progressDelay
        self.serverResumeTimeout = serverResumeTimeout
        let count = max(1, comic.numPages)
        let layout = defaults.string(forKey: "readerPageLayout").flatMap(ReaderPageLayout.init(rawValue:)) ?? .single
        pageCount = count
        pageLayout = layout
        let shifted = defaults.bool(forKey: Self.spreadShiftKey(comicKey))
        spreadsShifted = shifted
        mangaMode = defaults.bool(forKey: "readerMangaMode")
        fitMode = defaults.string(forKey: "readerFitMode").flatMap(ReaderFitMode.init(rawValue:)) ?? .page
        // The server counts pages from 1; this session's own progress wins over a stale browser listing.
        let savedPage = repository.knownProgress(for: comicKey) ?? comic.currentPage
        lastReportedPage = savedPage
        pageIndex = SpreadPairing(layout: layout, shifted: shifted).start(savedPage - 1, count: count)
    }

    var displayedPageRangeText: String {
        let indexes = displayedPageIndexes(for: pageIndex)
        guard let first = indexes.first, let last = indexes.last else { return "0 of \(pageCount)" }
        return first == last ? "\(first + 1) of \(pageCount)" : "\(first + 1)–\(last + 1) of \(pageCount)"
    }
    var canGoBackward: Bool { pageIndex > 0 }
    var canGoForward: Bool { (displayedPageIndexes(for: pageIndex).last ?? pageIndex) + 1 < pageCount }

    func open() async { await loadCurrentPages(resume: true) }
    func retry() async { await loadCurrentPages(forceRemote: true) }

    func goBackward() async {
        guard canGoBackward else { return }
        pageIndex = spreadStart(for: pageIndex - 1)
        if !suppressPageLoading { await loadCurrentPages() }
    }

    func goForward() async {
        guard canGoForward else { return }
        pageIndex = spreadStart(for: (displayedPageIndexes(for: pageIndex).last ?? pageIndex) + 1)
        if !suppressPageLoading { await loadCurrentPages() }
    }

    func leftArrow() async {
        if mangaMode { await goForward() } else { await goBackward() }
    }
    func rightArrow() async {
        if mangaMode { await goBackward() } else { await goForward() }
    }

    func loadCurrentPages(resume: Bool = false, forceRemote: Bool = false) async {
        generation += 1
        let currentGeneration = generation
        loadTask?.cancel()
        prefetchTasks.forEach { $0.cancel() }
        prefetchTasks = []
        let index = pageIndex
        let count = pageCount
        let pairing = self.pairing
        let storageGeneration = repository.generation(for: comicKey)
        let task = Task {
            try await loadSpread(index: index, count: count, pairing: pairing, resume: resume,
                                 forceRemote: forceRemote, storageGeneration: storageGeneration)
        }
        loadTask = task
        isLoading = true
        errorMessage = nil
        pages = []
        defer { if currentGeneration == generation { isLoading = false } }
        do {
            let spread = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard currentGeneration == generation, !Task.isCancelled else { return }
            pageCount = spread.count
            pageIndex = spread.index
            pages = orderedPages(spread.pages)
            prefetchAround(spread.pages.map(\.index))
            noteProgress(spread.pages.map(\.index))
        } catch {
            guard currentGeneration == generation, !error.isCancellation, !Task.isCancelled else { return }
            errorMessage = error.yacReaderDisplayMessage
        }
    }

    private func loadSpread(index: Int, count: Int, pairing: SpreadPairing, resume: Bool,
                            forceRemote: Bool, storageGeneration: [Int]) async throws -> Spread {
        try repository.checkAccess(to: comicKey, generation: storageGeneration)
        var index = index
        var count = count
        // A restored window's comic carries the page from when it was first opened, and that stale spread
        // may be cached. Ask the server where the reader is before trusting it; offline, fall back after a short wait.
        if resume, !forceRemote, repository.knownProgress(for: comicKey) == nil,
           let info = await serverResumeInfo() {
            try repository.checkAccess(to: comicKey, generation: storageGeneration)
            if let numPages = info.numPages, numPages > 0 { count = numPages }
            if let current = info.currentPage, (1...count).contains(current) {
                index = current - 1
                lastReportedPage = current
            }
        }
        var cached: [DisplayedReaderPage] = []
        if !forceRemote {
            for page in pairing.indexes(index, count: count) {
                guard let image = try await repository.cachedImage(for: key(page)) else { break }
                cached.append(DisplayedReaderPage(index: page, image: image))
            }
            if cached.count == pairing.indexes(index, count: count).count {
                return Spread(pages: cached, index: index, count: count)
            }
        }
        let info = try await ensureSession(force: forceRemote)
        try repository.checkAccess(to: comicKey, generation: storageGeneration)
        if let numPages = info?.numPages, numPages > 0 { count = numPages }
        if resume, repository.knownProgress(for: comicKey) == nil,
           let current = info?.currentPage, (1...count).contains(current) { index = current - 1 }
        index = pairing.start(index, count: count)
        var loaded: [DisplayedReaderPage] = []
        for page in pairing.indexes(index, count: count) {
            try repository.checkAccess(to: comicKey, generation: storageGeneration)
            let image: NSImage
            do {
                image = try await repository.image(for: key(page), client: client)
            } catch YACReaderClientError.httpStatus(424, _) {
                _ = try await ensureSession(force: true)
                try repository.checkAccess(to: comicKey, generation: storageGeneration)
                image = try await repository.image(for: key(page), client: client)
            }
            try Task.checkCancellation()
            loaded.append(DisplayedReaderPage(index: page, image: image))
        }
        return Spread(pages: loaded, index: index, count: count)
    }

    /// Opens the server session, giving up after `serverResumeTimeout` (the session keeps opening in the background).
    private func serverResumeInfo() async -> RemoteComicInfo? {
        let timeout = serverResumeTimeout
        let once = ResumeRace()
        return await withCheckedContinuation { (continuation: CheckedContinuation<RemoteComicInfo?, Never>) in
            Task { @MainActor in
                let info = try? await self.ensureSession()
                if once.claim() { continuation.resume(returning: info) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    private func ensureSession(force: Bool = false) async throws -> RemoteComicInfo? {
        if force {
            sessionGeneration += 1
            sessionTask?.cancel()
            sessionTask = nil
            remoteReady = false
        }
        if remoteReady { return nil }
        let currentGeneration = sessionGeneration
        if sessionTask == nil {
            sessionTask = Task { try await client.openRemoteComic(libraryID: comicKey.libraryID, comicID: comicKey.comicID) }
        }
        guard let task = sessionTask else { throw CancellationError() }
        do {
            let info = try await task.value
            guard currentGeneration == sessionGeneration else { throw CancellationError() }
            remoteReady = true
            sessionTask = nil
            return info
        } catch {
            if currentGeneration == sessionGeneration { sessionTask = nil }
            throw error
        }
    }

    func downloadComic() async {
        guard !isDownloading else { return }
        isDownloading = true
        downloadMessage = nil
        let storageGeneration = repository.generation(for: comicKey)
        let task = Task {
            for page in 0..<pageCount {
                try repository.checkAccess(to: comicKey, generation: storageGeneration)
                // Cached data still goes through validation, repairing corrupt pages when online.
                if try await !repository.hasValidPage(key(page)) {
                    _ = try await ensureSession()
                }
                try repository.checkAccess(to: comicKey, generation: storageGeneration)
                do {
                    try await repository.save(key(page), client: client)
                } catch YACReaderClientError.httpStatus(424, _) {
                    _ = try await ensureSession(force: true)
                    try repository.checkAccess(to: comicKey, generation: storageGeneration)
                    try await repository.save(key(page), client: client)
                }
                try repository.checkAccess(to: comicKey, generation: storageGeneration)
                downloadProgress = page + 1
            }
        }
        downloadTask = task
        defer { isDownloading = false; downloadTask = nil }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            downloadMessage = "Saved locally"
        } catch {
            downloadMessage = error.isCancellation ? "Download stopped" : error.yacReaderDisplayMessage
        }
        await updateCacheStats()
    }

    func cancelDownload() { downloadTask?.cancel() }

    func clearLocalComic() async {
        cancelDownload()
        prefetchTasks.forEach { $0.cancel() }
        do {
            try await repository.removeComic(comicKey)
            downloadMessage = "Local copy cleared"
        } catch {
            downloadMessage = error.localizedDescription
        }
        await updateCacheStats()
    }

    func cancel() {
        flushProgress()
        generation += 1
        sessionGeneration += 1
        loadTask?.cancel()
        layoutTask?.cancel()
        sessionTask?.cancel()
        sessionTask = nil
        remoteReady = false
        prefetchTasks.forEach { $0.cancel() }
        prefetchTasks = []
        downloadTask?.cancel()
        isLoading = false
    }

    /// Records the last visible page and reports it to the server once page turns settle.
    private func noteProgress(_ indexes: [Int]) {
        guard let last = indexes.max() else { return }
        let page = last + 1
        repository.recordProgress(page, for: comicKey)
        progressTask?.cancel()
        guard page != lastReportedPage else { pendingProgressPage = nil; return }
        pendingProgressPage = page
        let delay = progressDelay
        progressTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.sendPendingProgress()
        }
    }

    private func sendPendingProgress() async {
        guard let page = pendingProgressPage else { return }
        do {
            try await client.updateProgress(libraryID: comicKey.libraryID, comicID: comicKey.comicID, currentPage: page)
            lastReportedPage = page
            if pendingProgressPage == page { pendingProgressPage = nil }
        } catch {
            // Offline or server error: keep it pending for the next page turn or closing the reader.
        }
    }

    /// Sends unsent progress without waiting; the request outlives the closing reader.
    func flushProgress() {
        progressTask?.cancel()
        progressTask = nil
        guard let page = pendingProgressPage else { return }
        pendingProgressPage = nil
        lastReportedPage = page
        let client = client
        let key = comicKey
        Task { try? await client.updateProgress(libraryID: key.libraryID, comicID: key.comicID, currentPage: page) }
    }

    func updateCacheStats() async {
        let count = await repository.store.cachedPageCount(serverKey: comicKey.server, libraryID: comicKey.libraryID,
                                                          comicID: comicKey.comicID, pageCount: pageCount)
        guard !Task.isCancelled else { return }
        cachedPageCount = count
        if !isDownloading { downloadProgress = count }
        let size = await repository.store.formattedTotalSize()
        guard !Task.isCancelled else { return }
        localSizeText = size
    }

    var pairing: SpreadPairing { SpreadPairing(layout: pageLayout, shifted: spreadsShifted) }
    func displayedPageIndexes(for page: Int) -> [Int] { pairing.indexes(page, count: pageCount) }
    func spreadStart(for page: Int) -> Int { pairing.start(page, count: pageCount) }

    private var spreadShiftKey: String { Self.spreadShiftKey(comicKey) }
    private static func spreadShiftKey(_ key: ComicCacheKey) -> String {
        "readerSpreadShift|\(key.server)|\(key.libraryID.rawValue)|\(key.comicID.rawValue)"
    }
    private func key(_ page: Int) -> PageCacheKey { PageCacheKey(comic: comicKey, page: page) }
    private func orderedPages(_ pages: [DisplayedReaderPage]) -> [DisplayedReaderPage] {
        pages.sorted { mangaMode ? $0.index > $1.index : $0.index < $1.index }
    }
    private func prefetchAround(_ indexes: [Int]) {
        guard prefetchEnabled, remoteReady, let first = indexes.min(), let last = indexes.max() else { return }
        let storageGeneration = repository.generation(for: comicKey)
        // One sequential prefetch task bounds background work and shares requests with the foreground.
        prefetchTasks = [Task {
            for page in [last + 1, last + 2, first - 1, first - 2] where (0..<pageCount).contains(page) {
                do {
                    try repository.checkAccess(to: comicKey, generation: storageGeneration)
                    _ = try await repository.data(for: key(page), client: client, retries: 4)
                } catch { return }
            }
        }]
    }
}

/// Lets the first of two racing main-actor tasks resume a continuation.
@MainActor
private final class ResumeRace {
    private var claimed = false
    func claim() -> Bool {
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
