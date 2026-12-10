import AppKit
import Foundation

enum YACReaderClientError: LocalizedError, Equatable {
    case invalidBaseURL
    case invalidResponse
    case httpStatus(Int, String)
    case loadingPage
    case imageDecodeFailed

    /// Shown when the server keeps answering 412 "opening file": it hasn't finished opening the comic,
    /// usually because it's busy scanning, updating or converting a library.
    static let busyMessage = "The server is still opening this comic. It's probably busy scanning or updating a library. Try again in a minute."

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            "The server address is not valid."
        case .invalidResponse:
            "The server returned an invalid response."
        case .httpStatus(let status, let body):
            switch status {
            case 404:
                "YACReader could not find that library, folder, comic, or page."
            case 412:
                YACReaderClientError.busyMessage
            case 424:
                "YACReader no longer has an open remote reading session for this comic."
            default:
                body.isEmpty ? "Server returned HTTP \(status)." : "Server returned HTTP \(status): \(body)"
            }
        case .loadingPage:
            YACReaderClientError.busyMessage
        case .imageDecodeFailed:
            "The server returned image data that macOS could not display."
        }
    }
}

protocol YACReaderServing: Sendable {
    var baseURL: URL { get }
    var requestID: String { get }
    var cacheNamespace: String { get }
    func libraries() async throws -> [YACLibrary]
    func folderContent(libraryID: FlexibleID, folderID: FlexibleID) async throws -> [LibraryItem]
    func openRemoteComic(libraryID: FlexibleID, comicID: FlexibleID) async throws -> RemoteComicInfo
    /// Comics opened and not yet read in one library, most recently opened first.
    func reading(libraryID: FlexibleID) async throws -> [YACComic]
    func cover(libraryID: FlexibleID, hash: String) async throws -> NSImage
    func pageData(libraryID: FlexibleID, comicID: FlexibleID, page: Int, retries: Int) async throws -> Data
    /// Saves reading progress on the server. `currentPage` counts from 1, as YACReader stores it.
    func updateProgress(libraryID: FlexibleID, comicID: FlexibleID, currentPage: Int) async throws
}

final class YACReaderClient: YACReaderServing {
    static let rootFolderID = FlexibleID("1")

    let baseURL: URL
    let requestID: String
    let cacheNamespace: String
    private let session: URLSession
    private let decoder: JSONDecoder

    init(settings: ServerSettings, session: URLSession = .shared) throws {
        guard let baseURL = settings.baseURL else {
            throw YACReaderClientError.invalidBaseURL
        }
        self.baseURL = baseURL
        self.requestID = settings.requestID
        self.cacheNamespace = Self.cacheNamespace(for: baseURL)
        self.session = session
        self.decoder = JSONDecoder()
    }

    init(baseURL: URL, requestID: String = UUID().uuidString, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.requestID = requestID
        self.cacheNamespace = Self.cacheNamespace(for: baseURL)
        self.session = session
        self.decoder = JSONDecoder()
    }

    func version() async throws -> String {
        let data = try await data(for: request(path: "/v2/version"))
        return String(data: data, encoding: .utf8) ?? ""
    }

    func libraries() async throws -> [YACLibrary] {
        try await decoded([YACLibrary].self, path: "/v2/libraries")
    }

    func folderContent(libraryID: FlexibleID, folderID: FlexibleID) async throws -> [LibraryItem] {
        try await decoded([LibraryItem].self, path: "/v2/library/\(libraryID.rawValue)/folder/\(folderID.rawValue)/content")
    }

    func reading(libraryID: FlexibleID) async throws -> [YACComic] {
        try await decoded([YACComic].self, path: "/v2/library/\(libraryID.rawValue)/reading")
    }

    func openRemoteComic(libraryID: FlexibleID, comicID: FlexibleID) async throws -> RemoteComicInfo {
        let data = try await data(for: request(path: "/v2/library/\(libraryID.rawValue)/comic/\(comicID.rawValue)/remote"))
        let text = String(data: data, encoding: .utf8) ?? ""
        return RemoteComicInfo.parse(text)
    }

    func cover(hash: String) async throws -> NSImage {
        try await image(path: "/v2/library/0/cover/\(coverFileName(for: hash))")
    }

    func cover(libraryID: FlexibleID, hash: String) async throws -> NSImage {
        try await image(path: "/v2/library/\(libraryID.rawValue)/cover/\(coverFileName(for: hash))")
    }

    func page(libraryID: FlexibleID, comicID: FlexibleID, page: Int, retries: Int = 20) async throws -> NSImage {
        let data = try await pageData(libraryID: libraryID, comicID: comicID, page: page, retries: retries)
        guard let image = NSImage(data: data) else {
            throw YACReaderClientError.imageDecodeFailed
        }
        return image
    }

    func pageData(libraryID: FlexibleID, comicID: FlexibleID, page: Int, retries: Int = 20) async throws -> Data {
        var lastError: Error?
        for attempt in 0...max(0, retries) {
            try Task.checkCancellation()
            do {
                return try await data(for: request(path: "/v2/library/\(libraryID.rawValue)/comic/\(comicID.rawValue)/page/\(page)/remote"))
            } catch YACReaderClientError.httpStatus(412, _) {
                lastError = YACReaderClientError.loadingPage
                if attempt < retries {
                    try await Task.sleep(nanoseconds: Self.openingRetryDelay(afterAttempt: attempt))
                }
            }
        }
        throw lastError ?? YACReaderClientError.loadingPage
    }

    /// Wait before asking again for a page the server is still opening: 0.25 s, 0.5 s, 0.75 s, then 1 s.
    /// With the default 20 retries that's about 18 s before giving up.
    static func openingRetryDelay(afterAttempt attempt: Int) -> UInt64 {
        UInt64(min(attempt + 1, 4)) * 250_000_000
    }

    func updateProgress(libraryID: FlexibleID, comicID: FlexibleID, currentPage: Int) async throws {
        _ = try await data(for: progressRequest(libraryID: libraryID, comicID: comicID, currentPage: currentPage))
    }

    /// YACReaderLibrary reads the first body line as `currentPage:<n>` and marks the comic read when n equals its page count.
    func progressRequest(libraryID: FlexibleID, comicID: FlexibleID, currentPage: Int) -> URLRequest {
        request(path: "/v2/library/\(libraryID.rawValue)/comic/\(comicID.rawValue)/update", method: "POST",
                body: Data("currentPage:\(currentPage)".utf8))
    }

    func makeURL(path: String) -> URL {
        baseURL.appending(path: path)
    }

    func request(path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: makeURL(path: path))
        request.httpMethod = method
        request.httpBody = body
        request.setValue(requestID, forHTTPHeaderField: "x-request-id")
        if body != nil {
            request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func decoded<T: Decodable>(_ type: T.Type, path: String) async throws -> T {
        let data = try await data(for: request(path: path))
        return try decoder.decode(T.self, from: data)
    }

    private func image(path: String) async throws -> NSImage {
        let data = try await data(for: request(path: path))
        guard let image = NSImage(data: data) else {
            throw YACReaderClientError.imageDecodeFailed
        }
        return image
    }

    private func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw YACReaderClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw YACReaderClientError.httpStatus(http.statusCode, body)
        }
        return data
    }

    private func coverFileName(for hash: String) -> String {
        hash.lowercased().hasSuffix(".jpg") ? hash : "\(hash).jpg"
    }

    private static func cacheNamespace(for baseURL: URL) -> String {
        baseURL.absoluteString.utf8.map { String(format: "%02x", $0) }.joined()
    }
}

extension Error {
    var isCancellation: Bool {
        self is CancellationError || (self as NSError).domain == NSURLErrorDomain && (self as NSError).code == NSURLErrorCancelled
    }

    var yacReaderDisplayMessage: String {
        if let clientError = self as? YACReaderClientError {
            return clientError.localizedDescription
        }

        let nsError = self as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut:
                return "Could not reach the YACReader server. Check the host, port, server firewall, and that YACReaderLibrary Server is running. Also check System Settings → Privacy & Security → Local Network and allow BackIssueReader."
            default:
                return "Network error: \(nsError.localizedDescription)"
            }
        }

        if self is DecodingError {
            return "The server responded, but the app could not read the YACReader data format."
        }

        return localizedDescription
    }
}
