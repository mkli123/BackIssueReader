import AppKit
import SwiftUI
import XCTest
@testable import BackIssueReader

@MainActor
final class BackIssueReaderTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testDecodesLibraryIDsFromNumbersAndStrings() throws {
        let data = """
        [
          {"name":"Main","id":1,"uuid":"abc"},
          {"name":"Archive","id":"2","uuid":null}
        ]
        """.data(using: .utf8)!

        let libraries = try JSONDecoder().decode([YACLibrary].self, from: data)

        XCTAssertEqual(libraries.map(\.id.rawValue), ["1", "2"])
        XCTAssertEqual(libraries.map(\.name), ["Main", "Archive"])
    }

    func testDecodesFolderContent() throws {
        let data = """
        [
          {"type":"folder","id":"10","library_id":"1","folder_name":"Series","num_children":3,"first_comic_hash":"hash-a"},
          {"type":"comic","id":"20","library_id":"1","parent_id":"10","file_name":"Issue.cbz","hash":"hash-b","current_page":2,"num_pages":30,"read":false,"title":"Issue 1","cover_size_ratio":0.72}
        ]
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let items: [BackIssueReader.LibraryItem] = try decoder.decode([BackIssueReader.LibraryItem].self, from: data)

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, "Series")
        XCTAssertEqual(items[1].title, "Issue 1")
        XCTAssertEqual(items[1].coverHash, "hash-b")
    }

    func testRequestIncludesSessionHeaderAndBuildsURL() {
        let client = YACReaderClient(baseURL: URL(string: "http://server.local:8080")!, requestID: "session-1")

        let request = client.request(path: "/v2/libraries")

        XCTAssertEqual(request.url?.absoluteString, "http://server.local:8080/v2/libraries")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-request-id"), "session-1")
    }

    func testRootFolderIDMatchesYACReaderLibraryDatabaseRoot() {
        XCTAssertEqual(YACReaderClient.rootFolderID.rawValue, "1")
    }

    func testParsesRemoteComicInfo() {
        let text = """
        library:Comics
        libraryId:1
        previousComic:9
        nextComic:11
        comicid:10
        currentPage:4
        numpages:42
        """

        let info = RemoteComicInfo.parse(text)

        XCTAssertEqual(info.libraryID?.rawValue, "1")
        XCTAssertEqual(info.previousComicID?.rawValue, "9")
        XCTAssertEqual(info.nextComicID?.rawValue, "11")
        XCTAssertEqual(info.currentPage, 4)
        XCTAssertEqual(info.numPages, 42)
    }

    func testPageRetriesWhileServerLoads() async throws {
        let imageData = try Self.jpegData()
        let session = URLSession(configuration: .mocked)
        let client = YACReaderClient(baseURL: URL(string: "http://server.local:8080")!, requestID: "session-1", session: session)
        let calls = Locked(0)
        MockURLProtocol.requestHandler = { request in
            let call = calls.withValue { $0 += 1; return $0 }
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-request-id"), "session-1")
            if call == 1 {
                return (HTTPURLResponse(url: request.url!, statusCode: 412, httpVersion: nil, headerFields: nil)!, Data("loading".utf8))
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!, imageData)
        }

        let image = try await client.page(libraryID: FlexibleID("1"), comicID: FlexibleID("2"), page: 0, retries: 2)

        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertEqual(calls.withValue { $0 }, 2)
    }

    func testPageGivesUpWithBusyMessageWhenServerNeverFinishesOpening() async throws {
        let session = URLSession(configuration: .mocked)
        let client = YACReaderClient(baseURL: URL(string: "http://server.local:8080")!, requestID: "session-1", session: session)
        let calls = Locked(0)
        MockURLProtocol.requestHandler = { request in
            calls.withValue { $0 += 1 }
            return (HTTPURLResponse(url: request.url!, statusCode: 412, httpVersion: nil, headerFields: nil)!, Data("opening file".utf8))
        }

        do {
            _ = try await client.pageData(libraryID: FlexibleID("1"), comicID: FlexibleID("2"), page: 0, retries: 1)
            XCTFail("expected the busy-server error")
        } catch let error as YACReaderClientError {
            guard case .loadingPage = error else { return XCTFail("unexpected error \(error)") }
            XCTAssertEqual(error.yacReaderDisplayMessage, YACReaderClientError.busyMessage)
            XCTAssertTrue(error.yacReaderDisplayMessage.contains("Try again"))
        }
        XCTAssertEqual(calls.withValue { $0 }, 2)
        XCTAssertEqual(YACReaderClientError.httpStatus(412, "opening file").errorDescription, YACReaderClientError.busyMessage)
    }

    func testOpeningRetryDelayBacksOffToOneSecond() {
        let delays = (0..<20).map(YACReaderClient.openingRetryDelay(afterAttempt:))
        XCTAssertEqual(Array(delays.prefix(5)), [250_000_000, 500_000_000, 750_000_000, 1_000_000_000, 1_000_000_000])
        XCTAssertEqual(delays.reduce(0, +), 18_500_000_000)
    }

    @MainActor
    func testDoublePageLayoutUsesEvenSpreadStarts() throws {
        let model = ReaderViewModel(client: YACReaderClient(baseURL: URL(string: "http://server.local:8080")!), comic: Self.testComic(currentPage: 3, numPages: 9), suppressPageLoading: true, repository: makeRepository(), defaults: makeDefaults())

        model.pageLayout = BackIssueReader.ReaderPageLayout.double

        XCTAssertEqual(model.spreadStart(for: 0), 0)
        XCTAssertEqual(model.spreadStart(for: 1), 0)
        XCTAssertEqual(model.spreadStart(for: 3), 2)
        XCTAssertEqual(model.displayedPageIndexes(for: 3), [2, 3])
        XCTAssertEqual(model.displayedPageIndexes(for: 8), [8])
    }

    func testShiftedPairingPutsTheCoverAloneAndPairsEvenWithOdd() {
        let pairing = SpreadPairing(layout: .double, shifted: true)
        XCTAssertEqual(pairing.indexes(0, count: 9), [0])
        XCTAssertEqual(pairing.indexes(1, count: 9), [1, 2])
        XCTAssertEqual(pairing.indexes(2, count: 9), [1, 2])
        XCTAssertEqual(pairing.indexes(12, count: 20), [11, 12]) // pages 12 and 13
        XCTAssertEqual(pairing.indexes(8, count: 9), [7, 8])
        XCTAssertEqual(pairing.indexes(9, count: 10), [9])
        XCTAssertEqual(SpreadPairing(layout: .single, shifted: true).indexes(4, count: 9), [4])
    }

    @MainActor
    func testShiftingSpreadsKeepsThePlaceAndStepsThroughShiftedPairs() async throws {
        let model = ReaderViewModel(client: YACReaderClient(baseURL: URL(string: "http://server.local:8080")!), comic: Self.testComic(currentPage: 1, numPages: 6), suppressPageLoading: true, repository: makeRepository(), defaults: makeDefaults())
        model.pageLayout = .double
        model.pageIndex = model.spreadStart(for: 3)
        XCTAssertEqual(model.displayedPageIndexes(for: model.pageIndex), [2, 3])

        model.spreadsShifted = true
        XCTAssertEqual(model.displayedPageIndexes(for: model.pageIndex), [1, 2])

        var seen: [[Int]] = []
        while true {
            seen.append(model.displayedPageIndexes(for: model.pageIndex))
            guard model.canGoForward else { break }
            await model.goForward()
        }
        XCTAssertEqual(seen, [[1, 2], [3, 4], [5]])
        await model.goBackward()
        await model.goBackward()
        await model.goBackward()
        XCTAssertEqual(model.displayedPageIndexes(for: model.pageIndex), [0])
        XCTAssertFalse(model.canGoBackward)
    }

    @MainActor
    func testSpreadShiftIsRememberedPerComic() throws {
        let client = YACReaderClient(baseURL: URL(string: "http://server.local:8080")!)
        let defaults = makeDefaults()
        let repository = makeRepository()
        let comic = Self.testComic(currentPage: 13, numPages: 20)
        let first = ReaderViewModel(client: client, comic: comic, suppressPageLoading: true, repository: repository, defaults: defaults)
        first.pageLayout = .double
        first.spreadsShifted = true

        let reopened = ReaderViewModel(client: client, comic: comic, suppressPageLoading: true, repository: repository, defaults: defaults)
        XCTAssertTrue(reopened.spreadsShifted)
        XCTAssertEqual(reopened.displayedPageIndexes(for: reopened.pageIndex), [11, 12])

        let other = Self.testComic(currentPage: 13, numPages: 20, id: "21")
        XCTAssertFalse(ReaderViewModel(client: client, comic: other, suppressPageLoading: true, repository: repository, defaults: defaults).spreadsShifted)
    }

    @MainActor
    func testMangaModeReversesArrowNavigation() async throws {
        let model = ReaderViewModel(client: YACReaderClient(baseURL: URL(string: "http://server.local:8080")!), comic: Self.testComic(currentPage: 3, numPages: 10), suppressPageLoading: true, repository: makeRepository(), defaults: makeDefaults())
        model.pageLayout = BackIssueReader.ReaderPageLayout.double
        model.mangaMode = true

        await model.leftArrow()
        XCTAssertEqual(model.pageIndex, 4)

        await model.rightArrow()
        XCTAssertEqual(model.pageIndex, 2)
    }

    private static func jpegData(color: NSColor = .red) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<2 { for y in 0..<2 { bitmap.setColor(color, atX: x, y: y) } }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func makeDefaults() -> UserDefaults {
        // A suite named by an absolute path is stored at that path (plus .plist), so test preferences
        // land in the temporary directory instead of ~/Library/Preferences, where removing the domain
        // still leaves an empty file behind.
        let suite = FileManager.default.temporaryDirectory.appending(path: "BackIssueReaderTests-\(UUID().uuidString)").path
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: suite + ".plist")
        }
        return UserDefaults(suiteName: suite)!
    }

    private func makeRepository() -> PageRepository {
        let root = FileManager.default.temporaryDirectory.appending(path: "BackIssueReaderTests-\(UUID().uuidString)")
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        }
        return PageRepository(store: LocalComicStore(rootURL: root), images: ImageCache())
    }

    private static func testComic(currentPage: Int, numPages: Int, id: String = "20") -> YACComic {
        let data = """
        {"type":"comic","id":"\(id)","library_id":"1","parent_id":"10","file_name":"Issue.cbz","hash":"hash-b","current_page":\(currentPage),"num_pages":\(numPages),"read":false,"title":"Issue 1","cover_size_ratio":0.72}
        """.data(using: .utf8)!

        return try! JSONDecoder().decode(YACComic.self, from: data)
    }
}

private final class MockURLProtocol: URLProtocol {
    private static let handler = Locked<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)
    static var requestHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { handler.withValue { $0 } }
        set { handler.withValue { $0 = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            XCTFail("No request handler set")
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension URLSessionConfiguration {
    static var mocked: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return configuration
    }
}

/// The only unchecked Sendable helper: every access to its value is protected by a lock.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

private final class TestClient: YACReaderServing {
    let baseURL: URL
    let cacheNamespace: String
    let requestID = "test-session"
    let getLibraries: @Sendable () async throws -> [YACLibrary]
    let getFolder: @Sendable (FlexibleID, FlexibleID) async throws -> [BackIssueReader.LibraryItem]
    let open: @Sendable () async throws -> RemoteComicInfo
    let getPage: @Sendable (Int) async throws -> Data
    let progress: @Sendable (Int) async throws -> Void
    let getReading: @Sendable (FlexibleID) async throws -> [YACComic]

    init(server: String = "http://server.local:8080",
         libraries: @escaping @Sendable () async throws -> [YACLibrary] = { [] },
         folder: @escaping @Sendable (FlexibleID, FlexibleID) async throws -> [BackIssueReader.LibraryItem] = { _, _ in [] },
         open: @escaping @Sendable () async throws -> RemoteComicInfo = { RemoteComicInfo() },
         page: @escaping @Sendable (Int) async throws -> Data = { _ in throw URLError(.notConnectedToInternet) },
         progress: @escaping @Sendable (Int) async throws -> Void = { _ in },
         reading: @escaping @Sendable (FlexibleID) async throws -> [YACComic] = { _ in [] }) {
        baseURL = URL(string: server)!
        cacheNamespace = YACReaderClient(baseURL: baseURL).cacheNamespace
        getLibraries = libraries
        getFolder = folder
        self.open = open
        getPage = page
        self.progress = progress
        getReading = reading
    }
    func reading(libraryID: FlexibleID) async throws -> [YACComic] { try await getReading(libraryID) }
    func libraries() async throws -> [YACLibrary] { try await getLibraries() }
    func folderContent(libraryID: FlexibleID, folderID: FlexibleID) async throws -> [BackIssueReader.LibraryItem] { try await getFolder(libraryID, folderID) }
    func openRemoteComic(libraryID: FlexibleID, comicID: FlexibleID) async throws -> RemoteComicInfo { try await open() }
    func pageData(libraryID: FlexibleID, comicID: FlexibleID, page: Int, retries: Int) async throws -> Data { try await getPage(page) }
    func cover(libraryID: FlexibleID, hash: String) async throws -> NSImage { throw URLError(.notConnectedToInternet) }
    func updateProgress(libraryID: FlexibleID, comicID: FlexibleID, currentPage: Int) async throws { try await progress(currentPage) }
}

/// Intentionally ignores cancellation so stale responses exercise the generation guards.
private actor ControlledResponse<Value: Sendable> {
    nonisolated let requested = XCTestExpectation(description: "Request started")
    private var continuation: CheckedContinuation<Value, Error>?
    func value() async throws -> Value {
        try await withCheckedThrowingContinuation {
            continuation = $0
            requested.fulfill()
        }
    }
    func resolve(_ value: Value) { continuation?.resume(returning: value); continuation = nil }
    func fail(_ error: any Error) { continuation?.resume(throwing: error); continuation = nil }
}

extension BackIssueReaderTests {
    func testServerValidationAndInvalidSavedSettingsRecover() throws {
        for host in ["", " ", "ftp://server", "http://user:pass@server", "server/path", "server?query=1", "server:9000"] {
            XCTAssertNil(ServerSettings(host: host, port: 8080, requestID: "id").baseURL, host)
        }
        XCTAssertNil(ServerSettings(host: "server", port: 0, requestID: "id").baseURL)
        XCTAssertEqual(ServerSettings(host: " https://server.local/ ", port: 8443, requestID: "id").baseURL?.absoluteString,
                       "https://server.local:8443")
        XCTAssertEqual(ServerSettings(host: "[::1]", port: 8080, requestID: "id").baseURL?.absoluteString, "http://[::1]:8080")
        let defaults = makeDefaults()
        defaults.set(try JSONEncoder().encode(ServerSettings(host: "server/path", port: 8080, requestID: "id")), forKey: "serverSettings")
        let store = ServerSettingsStore(defaults: defaults)
        XCTAssertNil(store.settings)
        XCTAssertNotNil(store.validationMessage)
        store.save(host: "server.local", port: 8080)
        XCTAssertNil(store.validationMessage)
        XCTAssertNotNil(ServerSettingsStore(defaults: defaults).settings)
    }

    func testReaderContextPreservesOriginalServer() throws {
        let defaults = makeDefaults()
        let store = ServerSettingsStore(defaults: defaults)
        store.save(host: "first.local", port: 8080)
        let context = ReaderWindowContext(settings: try XCTUnwrap(store.settings), comic: Self.testComic(currentPage: 0, numPages: 2))
        store.clear()
        store.save(host: "second.local", port: 8080)
        let restored = try JSONDecoder().decode(ReaderWindowContext.self, from: JSONEncoder().encode(context))
        XCTAssertEqual(restored.settings.baseURL?.host, "first.local")
        XCTAssertEqual(store.settings?.baseURL?.host, "second.local")
    }

    func testCacheSeparatesServersAndDeduplicatesRequests() async throws {
        let repository = makeRepository()
        let comic = Self.testComic(currentPage: 0, numPages: 2)
        let firstData = try Self.jpegData(color: .red)
        let secondData = try Self.jpegData(color: .blue)
        let response = ControlledResponse<Data>()
        let calls = Locked(0)
        let first = TestClient(page: { _ in
            calls.withValue { $0 += 1 }
            return try await response.value()
        })
        let second = TestClient(server: "http://other.local:8080", page: { _ in secondData })
        let key = PageCacheKey(comic: ComicCacheKey(client: first, comic: comic), page: 0)
        let otherKey = PageCacheKey(comic: ComicCacheKey(client: second, comic: comic), page: 0)
        let one = Task { try await repository.data(for: key, client: first) }
        await fulfillment(of: [response.requested], timeout: 2)
        let two = Task { try await repository.data(for: key, client: first) }
        // Let the second waiter enter the repository while the transport is suspended.
        await Task.yield()
        await response.resolve(firstData)
        let oneData = try await one.value
        let twoData = try await two.value
        XCTAssertEqual(oneData, twoData)
        XCTAssertEqual(calls.withValue { $0 }, 1)
        let firstImage = try await repository.image(for: key, client: first)
        let secondImage = try await repository.image(for: otherKey, client: second)
        XCTAssertFalse(firstImage === secondImage)
        XCTAssertNotEqual(key.memoryKey, otherKey.memoryKey)
        let otherData = try await repository.data(for: otherKey, client: second)
        XCTAssertEqual(otherData, secondData)
    }

    func testCancelledWaiterDoesNotCancelSharedRequest() async throws {
        let repository = makeRepository()
        let response = ControlledResponse<Data>()
        let data = try Self.jpegData()
        let client = TestClient(page: { _ in try await response.value() })
        let key = PageCacheKey(comic: ComicCacheKey(client: client, comic: Self.testComic(currentPage: 0, numPages: 1)), page: 0)
        let first = Task { try await repository.data(for: key, client: client) }
        await fulfillment(of: [response.requested], timeout: 2)
        let second = Task { try await repository.data(for: key, client: client) }
        await Task.yield()
        first.cancel()
        await response.resolve(data)
        do { _ = try await first.value; XCTFail("Cancelled waiter returned data") } catch { XCTAssertTrue(error.isCancellation) }
        let result = try await second.value
        XCTAssertEqual(result, data)
    }

    func testClearDuringFetchPreventsLateWrite() async throws {
        let repository = makeRepository()
        let response = ControlledResponse<Data>()
        let data = try Self.jpegData()
        let client = TestClient(page: { _ in try await response.value() })
        let key = PageCacheKey(comic: ComicCacheKey(client: client, comic: Self.testComic(currentPage: 0, numPages: 1)), page: 0)
        let fetch = Task { try await repository.data(for: key, client: client) }
        await fulfillment(of: [response.requested], timeout: 2)
        let clear = Task { try await repository.removeAll() }
        while !repository.isClearing { await Task.yield() }
        await response.resolve(data)
        try await clear.value
        do { _ = try await fetch.value; XCTFail("Deleted request returned data") } catch { XCTAssertTrue(error.isCancellation) }
        let stored = await repository.store.hasPage(serverKey: key.comic.server, libraryID: key.comic.libraryID, comicID: key.comic.comicID, page: 0)
        XCTAssertFalse(stored)
        XCTAssertNil(repository.images.image(for: key.memoryKey))
    }

    func testCorruptCacheRefetchesAndCanReadOffline() async throws {
        let repository = makeRepository()
        let data = try Self.jpegData()
        let client = TestClient(page: { _ in data })
        let comic = Self.testComic(currentPage: 0, numPages: 2)
        let key = PageCacheKey(comic: ComicCacheKey(client: client, comic: comic), page: 0)
        try await repository.store.savePageData(Data("broken".utf8), serverKey: key.comic.server, libraryID: key.comic.libraryID, comicID: key.comic.comicID, page: 0)
        let repaired = try await repository.data(for: key, client: client)
        XCTAssertEqual(repaired, data)
        let sessionCalls = Locked(0)
        let pageCalls = Locked(0)
        let offline = TestClient(open: {
            sessionCalls.withValue { $0 += 1 }
            throw URLError(.notConnectedToInternet)
        }, page: { _ in
            pageCalls.withValue { $0 += 1 }
            throw URLError(.notConnectedToInternet)
        })
        let model = ReaderViewModel(client: offline, comic: comic, repository: repository, defaults: makeDefaults(), prefetchEnabled: false)
        await model.open()
        XCTAssertEqual(model.pages.map(\.index), [0])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(sessionCalls.withValue { $0 }, 1, "Opening asks the server once for the current page")
        XCTAssertEqual(pageCalls.withValue { $0 }, 0, "Cached pages are read offline without fetching")
        await model.goForward()
        XCTAssertNotNil(model.errorMessage)
    }

    func testReaderRejectsOlderPageResponse() async throws {
        let repository = makeRepository()
        let first = ControlledResponse<Data>()
        let data = try Self.jpegData()
        let client = TestClient(page: { page in page == 0 ? try await first.value() : data })
        let model = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 0, numPages: 3),
                                    repository: repository, defaults: makeDefaults(), prefetchEnabled: false)
        let opening = Task { await model.open() }
        await fulfillment(of: [first.requested], timeout: 2)
        await model.goForward()
        XCTAssertEqual(model.pages.map(\.index), [1])
        await first.resolve(data)
        await opening.value
        XCTAssertEqual(model.pageIndex, 1)
        XCTAssertEqual(model.pages.map(\.index), [1])
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    func testReaderReopensExpiredSession() async throws {
        let opens = Locked(0)
        let requests = Locked(0)
        let data = try Self.jpegData()
        let client = TestClient(open: { opens.withValue { $0 += 1 }; return RemoteComicInfo() }, page: { _ in
            let request = requests.withValue { $0 += 1; return $0 }
            if request == 1 { throw YACReaderClientError.httpStatus(424, "expired") }
            return data
        })
        let model = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 0, numPages: 1),
                                    repository: makeRepository(), defaults: makeDefaults(), prefetchEnabled: false)
        await model.open()
        XCTAssertEqual(opens.withValue { $0 }, 2)
        XCTAssertEqual(model.pages.map(\.index), [0])
        XCTAssertNil(model.errorMessage)
    }

    func testDownloadDoesNotPopulateImageCacheAndClearUpdatesReaders() async throws {
        let data = try Self.jpegData()
        let repository = makeRepository()
        let client = TestClient(page: { _ in data })
        let comic = Self.testComic(currentPage: 0, numPages: 3)
        let first = ReaderViewModel(client: client, comic: comic, repository: repository, defaults: makeDefaults(), prefetchEnabled: false)
        let second = ReaderViewModel(client: client, comic: comic, repository: repository, defaults: makeDefaults(), prefetchEnabled: false)
        await first.downloadComic()
        XCTAssertEqual(first.cachedPageCount, 3)
        for page in 0..<3 {
            XCTAssertNil(repository.images.image(for: PageCacheKey(comic: first.comicKey, page: page).memoryKey))
        }
        await second.updateCacheStats()
        XCTAssertEqual(second.cachedPageCount, 3)
        let revision = repository.revision
        await first.clearLocalComic()
        XCTAssertGreaterThan(repository.revision, revision)
        await second.updateCacheStats()
        XCTAssertEqual(second.cachedPageCount, 0)
    }

    func testBrowserRejectsStaleFolderAndRefreshesSelection() async throws {
        let first = ControlledResponse<[BackIssueReader.LibraryItem]>()
        let library = YACLibrary(id: FlexibleID("1"), name: "Main", uuid: nil)
        let calls = Locked([String]())
        let comic = Self.testComic(currentPage: 0, numPages: 2)
        let client = TestClient(libraries: { [library] }, folder: { _, folder in
            calls.withValue { $0.append(folder.rawValue) }
            if folder.rawValue == "1" { return try await first.value() }
            return [.comic(comic)]
        })
        let model = BrowserViewModel(client: client, repository: makeRepository())
        let root = Task { await model.selectLibrary(library) }
        await fulfillment(of: [first.requested], timeout: 2)
        let folder = YACFolder(id: FlexibleID("10"), libraryID: library.id, name: "Series", firstComicHash: "", numChildren: 1)
        await model.openFolder(folder)
        await first.resolve([])
        await root.value
        XCTAssertEqual(model.items, [.comic(comic)])
        XCTAssertEqual(model.selected, .folder(library.id, folder.id))
        await model.loadLibraries()
        XCTAssertEqual(calls.withValue { $0 }, ["1", "10", "10"])
        XCTAssertEqual(model.folderTrail, [folder])
        XCTAssertFalse(model.isLoading)
    }

    func testInvalidBreadcrumbDoesNotCrash() async {
        let model = BrowserViewModel(client: TestClient(), repository: makeRepository())
        await model.goToTrailIndex(99)
        XCTAssertTrue(model.folderTrail.isEmpty)
    }
}

extension BackIssueReaderTests {
    func testFitWidthScrollsTallPagesAtNarrowAndWideSizes() async throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 240, pixelsHigh: 900,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 240, height: 900).fill()
        for (index, color) in [NSColor.systemBlue, .systemOrange, .systemGreen, .systemPurple, .systemRed, .systemTeal].enumerated() {
            color.setFill()
            NSRect(x: 8, y: index * 150 + 8, width: 224, height: 134).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let comic = Self.testComic(currentPage: 0, numPages: 2)
        let client = TestClient(page: { _ in data })
        let repository = makeRepository()
        let key = ComicCacheKey(client: client, comic: comic)
        for page in 0..<2 {
            try await repository.store.savePageData(data, serverKey: key.server, libraryID: key.libraryID, comicID: key.comicID, page: page)
        }
        let defaults = makeDefaults()
        defaults.set("width", forKey: "readerFitMode")
        let model = ReaderViewModel(client: client, comic: comic, suppressPageLoading: true, repository: repository, defaults: defaults, prefetchEnabled: false)
        await model.open()

        let hosting = NSHostingView(rootView: ReaderView(comic: comic, viewModel: model)
            .environment(\.colorScheme, .dark))
        hosting.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 780),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close(); model.cancel() }
        for (name, size, layout, fit) in [
            ("wide-fit-width", NSSize(width: 1100, height: 780), ReaderPageLayout.single, ReaderFitMode.width),
            ("narrow-fit-width", NSSize(width: 640, height: 440), ReaderPageLayout.single, ReaderFitMode.width),
            ("wide-two-pages", NSSize(width: 1100, height: 780), ReaderPageLayout.double, ReaderFitMode.page)
        ] {
            model.pageLayout = layout
            model.fitMode = fit
            window.setContentSize(size)
            hosting.layoutSubtreeIfNeeded()
            // Pump pending SwiftUI layout work before inspecting native scroll geometry.
            await Task.yield()
            await model.loadCurrentPages()
            hosting.layoutSubtreeIfNeeded()
            XCTAssertFalse(model.isLoading)
            XCTAssertEqual(model.pages.count, layout == .single ? 1 : 2)
            if fit == .width {
                let scroll = try XCTUnwrap(Self.scrollView(in: hosting))
                let document = try XCTUnwrap(scroll.documentView)
                XCTAssertGreaterThan(document.frame.height, scroll.contentSize.height * 2)
                XCTAssertLessThanOrEqual(document.frame.width, scroll.contentSize.width + 1)
            }
            let snapshot = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: snapshot)
            let image = NSImage(size: hosting.bounds.size)
            image.addRepresentation(snapshot)
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            // Optional local visual review; normal test runs only keep xcresult attachments.
            if let directory = ProcessInfo.processInfo.environment["YACREADER_SNAPSHOT_DIR"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try XCTUnwrap(snapshot.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory).appending(path: "\(name).png"))
            }
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}

extension BackIssueReaderTests {
    func testClearWhileOpeningRemoteSessionPreventsNewPageRequests() async throws {
        let repository = makeRepository()
        let opening = ControlledResponse<RemoteComicInfo>()
        let pageRequests = Locked(0)
        let data = try Self.jpegData()
        let client = TestClient(open: { try await opening.value() }, page: { _ in
            pageRequests.withValue { $0 += 1 }
            return data
        })
        let model = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 0, numPages: 1),
                                    repository: repository, defaults: makeDefaults(), prefetchEnabled: false)
        let task = Task { await model.open() }
        await fulfillment(of: [opening.requested], timeout: 2)
        try await repository.removeAll()
        await opening.resolve(RemoteComicInfo())
        await task.value
        XCTAssertEqual(pageRequests.withValue { $0 }, 0)
        XCTAssertTrue(model.pages.isEmpty)
        XCTAssertFalse(model.isLoading)
    }
}

extension BackIssueReaderTests {
    func testResumesAtServerPageCountedFromOne() {
        let client = TestClient()
        let first = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 1, numPages: 9), suppressPageLoading: true,
                                    repository: makeRepository(), defaults: makeDefaults())
        XCTAssertEqual(first.pageIndex, 0)
        let fifth = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 5, numPages: 9), suppressPageLoading: true,
                                    repository: makeRepository(), defaults: makeDefaults())
        XCTAssertEqual(fifth.pageIndex, 4)
        let finished = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 9, numPages: 9), suppressPageLoading: true,
                                       repository: makeRepository(), defaults: makeDefaults())
        XCTAssertEqual(finished.pageIndex, 8)
    }

    func testProgressRequestUsesServerFormat() throws {
        let client = YACReaderClient(baseURL: URL(string: "http://server.local:8080")!, requestID: "abc")
        let request = client.progressRequest(libraryID: FlexibleID("2"), comicID: FlexibleID("20"), currentPage: 7)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://server.local:8080/v2/library/2/comic/20/update")
        XCTAssertEqual(request.httpBody.flatMap { String(data: $0, encoding: .utf8) }, "currentPage:7")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-request-id"), "abc")
    }

    func testReportsSettledPageTurnsCountedFromOne() async throws {
        let data = try Self.jpegData()
        let reported = Locked<[Int]>([])
        let sent = XCTestExpectation(description: "Progress sent")
        let client = TestClient(page: { _ in data }, progress: { page in
            reported.withValue { $0.append(page) }
            sent.fulfill()
        })
        let model = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 1, numPages: 5),
                                    repository: makeRepository(), defaults: makeDefaults(), prefetchEnabled: false,
                                    progressDelay: .milliseconds(300))
        await model.open()
        await model.goForward()
        await model.goForward()
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(reported.withValue { $0 }, [3], "Only the settled page is sent, not each turn or the unchanged opening page")
    }

    func testClosingReaderSendsUnsentProgress() async throws {
        let data = try Self.jpegData()
        let sent = XCTestExpectation(description: "Progress sent on close")
        let reported = Locked<[Int]>([])
        let client = TestClient(page: { _ in data }, progress: { page in
            reported.withValue { $0.append(page) }
            sent.fulfill()
        })
        let model = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 1, numPages: 5),
                                    repository: makeRepository(), defaults: makeDefaults(), prefetchEnabled: false,
                                    progressDelay: .seconds(60))
        await model.open()
        await model.goForward()
        model.cancel()
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(reported.withValue { $0 }, [2])
    }

    func testTwoPageSpreadReportsItsLastPageSoTheFinalSpreadMarksRead() async throws {
        let data = try Self.jpegData()
        let sent = XCTestExpectation(description: "Progress sent")
        let reported = Locked<[Int]>([])
        let client = TestClient(page: { _ in data }, progress: { page in
            reported.withValue { $0.append(page) }
            sent.fulfill()
        })
        let defaults = makeDefaults()
        defaults.set(ReaderPageLayout.double.rawValue, forKey: "readerPageLayout")
        let model = ReaderViewModel(client: client, comic: Self.testComic(currentPage: 1, numPages: 4),
                                    repository: makeRepository(), defaults: defaults, prefetchEnabled: false,
                                    progressDelay: .milliseconds(20))
        await model.open()
        await model.goForward()
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(model.pages.map(\.index), [2, 3])
        XCTAssertEqual(reported.withValue { $0 }, [4])
    }

    func testReopenedReaderResumesFromThisSessionsProgress() async throws {
        let data = try Self.jpegData()
        let repository = makeRepository()
        let client = TestClient(page: { _ in data })
        let stale = Self.testComic(currentPage: 1, numPages: 6)
        let first = ReaderViewModel(client: client, comic: stale, repository: repository, defaults: makeDefaults(),
                                    prefetchEnabled: false, progressDelay: .seconds(60))
        await first.open()
        await first.goForward()
        await first.goForward()
        first.cancel()
        let reopened = ReaderViewModel(client: client, comic: stale, repository: repository, defaults: makeDefaults(),
                                       prefetchEnabled: false)
        XCTAssertEqual(reopened.pageIndex, 2)
        await reopened.open()
        XCTAssertEqual(reopened.pages.map(\.index), [2], "Cached pages must not send the reader back to the stale tile's page")
    }
}

extension BackIssueReaderTests {
    private static func readingComic(id: String, library: String, opened: Int64?) -> YACComic {
        let time = opened.map { ",\"last_time_opened\":\($0)" } ?? ""
        let data = """
        {"type":"comic","id":"\(id)","library_id":"\(library)","file_name":"\(id).cbz","hash":"h\(id)","current_page":3,"num_pages":10,"read":false,"has_been_opened":true\(time)}
        """.data(using: .utf8)!
        return try! JSONDecoder().decode(YACComic.self, from: data)
    }

    func testDecodesOpenedStateAndToleratesOlderServers() {
        let comic = Self.readingComic(id: "5", library: "1", opened: 1_700_000_000)
        XCTAssertEqual(comic.hasBeenOpened, true)
        XCTAssertEqual(comic.lastTimeOpened, 1_700_000_000)
        let old = Self.testComic(currentPage: 1, numPages: 10)
        XCTAssertNil(old.hasBeenOpened)
        XCTAssertNil(old.lastTimeOpened)
    }

    func testReadingStatusForBadges() {
        XCTAssertEqual(Self.testComic(currentPage: 1, numPages: 10).readingStatus(), .unread, "Page 1 is the server default for unopened comics")
        XCTAssertEqual(Self.testComic(currentPage: 4, numPages: 10).readingStatus(), .inProgress(page: 4, of: 10))
        XCTAssertEqual(Self.readingComic(id: "5", library: "1", opened: nil).readingStatus(), .inProgress(page: 3, of: 10))
        XCTAssertEqual(Self.testComic(currentPage: 10, numPages: 10).readingStatus(), .read)
        XCTAssertEqual(Self.testComic(currentPage: 1, numPages: 10).readingStatus(sessionPage: 1), .inProgress(page: 1, of: 10),
                       "Opening a comic in this session counts as started")
        XCTAssertEqual(Self.testComic(currentPage: 4, numPages: 10).readingStatus(sessionPage: 10), .read)
        XCTAssertEqual(ReadingStatus.inProgress(page: 5, of: 10).fraction, 0.5)
        XCTAssertEqual(ReadingStatus.inProgress(page: 5, of: 10).label, "Page 5 of 10")
    }

    func testBadgesFollowProgressFromOpenReaders() async throws {
        let data = try Self.jpegData()
        let repository = makeRepository()
        let client = TestClient(page: { _ in data })
        let comic = Self.testComic(currentPage: 1, numPages: 3)
        XCTAssertEqual(repository.readingStatus(of: comic, client: client), .unread)
        let reader = ReaderViewModel(client: client, comic: comic, repository: repository, defaults: makeDefaults(),
                                     prefetchEnabled: false, progressDelay: .seconds(60))
        await reader.open()
        await reader.goForward()
        XCTAssertEqual(repository.readingStatus(of: comic, client: client), .inProgress(page: 2, of: 3))
        await reader.goForward()
        XCTAssertEqual(repository.readingStatus(of: comic, client: client), .read)
        reader.cancel()
    }

    func testContinueReadingMergesLibrariesNewestFirstAndSkipsAFailingLibrary() async {
        let libraries = ["1", "2", "3"].map { YACLibrary(id: FlexibleID($0), name: "L\($0)", uuid: nil) }
        let older = Self.readingComic(id: "7", library: "1", opened: 100)
        let newest = Self.readingComic(id: "7", library: "2", opened: 300)
        let middle = Self.readingComic(id: "8", library: "1", opened: 200)
        let client = TestClient(libraries: { libraries }, reading: { library in
            switch library.rawValue {
            case "1": return [middle, older]
            case "2": return [newest]
            default: throw URLError(.timedOut)
            }
        })
        let model = BrowserViewModel(client: client, repository: makeRepository())
        await model.loadLibraries()
        await model.showContinueReading()
        XCTAssertEqual(model.selected, .continueReading)
        XCTAssertEqual(model.items, [newest, middle, older].map(LibraryItem.comic))
        XCTAssertEqual(Set(model.items.map(\.id)).count, 3, "Same comic ID in two libraries must stay distinct")
        XCTAssertNil(model.errorMessage)
        await model.loadLibraries()
        XCTAssertEqual(model.selected, .continueReading, "Refresh keeps Continue Reading selected")
        XCTAssertEqual(model.items.count, 3)
    }

    func testContinueReadingShowsErrorWhenEveryLibraryFails() async {
        let library = YACLibrary(id: FlexibleID("1"), name: "Main", uuid: nil)
        let client = TestClient(libraries: { [library] }, reading: { _ in throw URLError(.cannotConnectToHost) })
        let model = BrowserViewModel(client: client, repository: makeRepository())
        await model.loadLibraries()
        await model.showContinueReading()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }
}

@MainActor
private final class FakeOpener: AppOpening {
    var installed = true
    var opened: [URL] = []
    func applicationURL(bundleIdentifier: String) -> URL? {
        installed && bundleIdentifier == "com.yacreader.YACReader" ? URL(fileURLWithPath: "/Applications/YACReader.app") : nil
    }
    func open(_ url: URL, withApplicationAt application: URL) async throws { opened.append(url) }
}

extension BackIssueReaderTests {
    private static func realJPEGData() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:]))
    }

    private static func unzip(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeExportRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "handoff-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testHandoffSavesEveryPageAsNumberedImagesAndOpensYACReader() async throws {
        let jpeg = try Self.realJPEGData()
        let png = try Self.jpegData() // the shared helper encodes PNG
        let requested = Locked([Int]())
        let client = TestClient(open: { RemoteComicInfo(numPages: 3) }, page: { page in
            requested.withValue { $0.append(page) }
            return page == 1 ? png : jpeg
        })
        let opener = FakeOpener()
        let root = makeExportRoot()
        let handoff = YACReaderHandoff(repository: makeRepository(), exportRoot: root, opener: opener)
        let comic = Self.testComic(currentPage: 1, numPages: 3)
        await handoff.run(comic, client: client)
        XCTAssertNil(handoff.errorMessage)
        XCTAssertNil(handoff.job)
        let file = handoff.file(for: comic)
        XCTAssertEqual(opener.opened, [file])
        XCTAssertEqual(file.lastPathComponent, "Issue 1.cbz")
        XCTAssertEqual(try Self.unzip(["-Z1", file.path]).split(separator: "\n"), ["001.jpg", "002.png", "003.jpg"])
        XCTAssertTrue(try Self.unzip(["-t", file.path]).contains("No errors detected"))
        XCTAssertEqual(requested.withValue { $0 }.sorted(), [0, 1, 2], "Pages are 0-based on the server")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
                       ["Issue 1.cbz"], "No staging file left behind")

        // A finished copy is reused: no network at all the second time.
        let offline = TestClient(open: { throw URLError(.notConnectedToInternet) })
        let again = YACReaderHandoff(repository: makeRepository(), exportRoot: root, opener: opener)
        await again.run(comic, client: offline)
        XCTAssertNil(again.errorMessage)
        XCTAssertEqual(opener.opened, [file, file])
    }

    func testHandoffFailureLeavesNoPartialCopyAndDoesNotOpen() async throws {
        let jpeg = try Self.jpegData()
        let client = TestClient(open: { RemoteComicInfo(numPages: 3) }, page: { page in
            if page == 2 { throw URLError(.networkConnectionLost) }
            return jpeg
        })
        let opener = FakeOpener()
        let root = makeExportRoot()
        let handoff = YACReaderHandoff(repository: makeRepository(), exportRoot: root, opener: opener)
        let comic = Self.testComic(currentPage: 1, numPages: 3)
        await handoff.run(comic, client: client)
        XCTAssertNotNil(handoff.errorMessage)
        XCTAssertTrue(opener.opened.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: handoff.file(for: comic).path))
        let parent = handoff.file(for: comic).deletingLastPathComponent()
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [], [])
    }

    func testHandoffReopensTheServerSessionWhenAnotherComicTookIt() async throws {
        let jpeg = try Self.jpegData()
        let opens = Locked(0)
        let failedOnce = Locked(false)
        let client = TestClient(open: {
            opens.withValue { $0 += 1 }
            return RemoteComicInfo(numPages: 2)
        }, page: { page in
            if page == 1, !failedOnce.withValue({ let was = $0; $0 = true; return was }) {
                throw YACReaderClientError.httpStatus(424, "")
            }
            return jpeg
        })
        let opener = FakeOpener()
        let handoff = YACReaderHandoff(repository: makeRepository(), exportRoot: makeExportRoot(), opener: opener)
        await handoff.run(Self.testComic(currentPage: 1, numPages: 2), client: client)
        XCTAssertNil(handoff.errorMessage)
        XCTAssertEqual(opens.withValue { $0 }, 2)
        XCTAssertEqual(opener.opened.count, 1)
    }

    func testHandoffExplainsWhenYACReaderIsMissing() async {
        let opener = FakeOpener()
        opener.installed = false
        let handoff = YACReaderHandoff(repository: makeRepository(), exportRoot: makeExportRoot(), opener: opener)
        XCTAssertFalse(handoff.isYACReaderInstalled)
        await handoff.run(Self.testComic(currentPage: 1, numPages: 2), client: TestClient(open: {
            XCTFail("Nothing should be fetched"); return RemoteComicInfo()
        }))
        XCTAssertEqual(handoff.errorMessage?.contains("isn't installed"), true)
    }

    func testHandoffFileNamesAndImageTypes() {
        XCTAssertEqual(YACReaderHandoff.safeName("Saga: Vol. 1/2"), "Saga- Vol. 1-2")
        XCTAssertEqual(YACReaderHandoff.safeName(" .. "), "Comic")
        XCTAssertEqual(YACReaderHandoff.fileExtension(for: Data([0xFF, 0xD8, 0xFF])), "jpg")
        XCTAssertEqual(YACReaderHandoff.fileExtension(for: Data([0x89, 0x50, 0x4E, 0x47])), "png")
        XCTAssertEqual(YACReaderHandoff.fileExtension(for: Data("GIF89a".utf8)), "gif")
        XCTAssertEqual(YACReaderHandoff.fileExtension(for: Data("RIFF\0\0\0\0WEBP".utf8)), "webp")
        let untitled = try! JSONDecoder().decode(YACComic.self, from: Data(#"{"id":"1","library_id":"1","file_name":"2000 Gerald McBoing Boing.cbz","hash":"h","current_page":1,"num_pages":18,"read":false}"#.utf8))
        XCTAssertEqual(YACReaderHandoff.baseName(for: untitled), "2000 Gerald McBoing Boing")
        XCTAssertEqual(YACReaderHandoff.baseName(for: Self.testComic(currentPage: 1, numPages: 2)), "Issue 1")
        XCTAssertEqual(CBZWriter.crc32(Data("123456789".utf8)), 0xCBF4_3926, "Standard CRC-32 check value")
    }
}

extension BackIssueReaderTests {
    /// Two repositories on one disk store stand in for the app before and after a relaunch.
    private func makeRelaunchedRepositories() -> (PageRepository, () -> PageRepository) {
        let root = FileManager.default.temporaryDirectory.appending(path: "BackIssueReaderTests-\(UUID().uuidString)")
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        }
        let first = PageRepository(store: LocalComicStore(rootURL: root), images: ImageCache())
        return (first, { PageRepository(store: LocalComicStore(rootURL: root), images: ImageCache()) })
    }

    /// Caches the stale opening page on disk, as a reader window does before the app quits.
    private func cacheStalePage(_ comic: YACComic, in repository: PageRepository) async throws {
        let data = try Self.jpegData()
        let reader = ReaderViewModel(client: TestClient(page: { _ in data }), comic: comic, repository: repository,
                                     defaults: makeDefaults(), prefetchEnabled: false, progressDelay: .seconds(60))
        await reader.open()
        XCTAssertEqual(reader.pages.map(\.index), [0])
        reader.cancel()
    }

    func testRestoredReaderResumesAtServerPageEvenWhenStaleSpreadIsCached() async throws {
        let (before, relaunch) = makeRelaunchedRepositories()
        let stale = Self.testComic(currentPage: 1, numPages: 6)
        try await cacheStalePage(stale, in: before)
        let data = try Self.jpegData()
        let reported = Locked<[Int]>([])
        let client = TestClient(open: { RemoteComicInfo(numPages: 6, currentPage: 4) }, page: { _ in data },
                                progress: { page in reported.withValue { $0.append(page) } })
        let restored = ReaderViewModel(client: client, comic: stale, repository: relaunch(), defaults: makeDefaults(),
                                       prefetchEnabled: false, progressDelay: .milliseconds(20))
        await restored.open()
        XCTAssertEqual(restored.pages.map(\.index), [3])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(reported.withValue { $0 }, [], "The server's own page isn't sent back to it")
    }

    func testRestoredReaderOpensCachedSpreadWhenServerIsUnreachable() async throws {
        let (before, relaunch) = makeRelaunchedRepositories()
        let stale = Self.testComic(currentPage: 1, numPages: 6)
        try await cacheStalePage(stale, in: before)
        let client = TestClient(open: { throw URLError(.cannotConnectToHost) })
        let restored = ReaderViewModel(client: client, comic: stale, repository: relaunch(), defaults: makeDefaults(),
                                       prefetchEnabled: false)
        await restored.open()
        XCTAssertEqual(restored.pages.map(\.index), [0])
        XCTAssertNil(restored.errorMessage)
    }

    func testRestoredReaderStopsWaitingForASlowServer() async throws {
        let (before, relaunch) = makeRelaunchedRepositories()
        let stale = Self.testComic(currentPage: 1, numPages: 6)
        try await cacheStalePage(stale, in: before)
        let response = ControlledResponse<RemoteComicInfo>()
        let client = TestClient(open: { try await response.value() })
        let restored = ReaderViewModel(client: client, comic: stale, repository: relaunch(), defaults: makeDefaults(),
                                       prefetchEnabled: false, serverResumeTimeout: .milliseconds(50))
        let started = ContinuousClock.now
        await restored.open()
        XCTAssertEqual(restored.pages.map(\.index), [0])
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
        await response.fail(URLError(.timedOut))
    }

    func testFailedRefreshReplacesOldTilesWithTheError() async {
        let library = YACLibrary(id: FlexibleID("1"), name: "Main", uuid: nil)
        let comic = Self.testComic(currentPage: 0, numPages: 2)
        let offline = Locked(false)
        let client = TestClient(libraries: {
            if offline.withValue({ $0 }) { throw URLError(.cannotConnectToHost) }
            return [library]
        }, folder: { _, _ in [.comic(comic)] })
        let model = BrowserViewModel(client: client, repository: makeRepository())
        await model.loadLibraries()
        XCTAssertEqual(model.items, [.comic(comic)])
        offline.withValue { $0 = true }
        await model.loadLibraries()
        XCTAssertTrue(model.items.isEmpty, "The error must not be drawn over the previous tiles")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }
}
