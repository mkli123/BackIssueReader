import Foundation

struct FlexibleID: Hashable, Codable, Sendable, CustomStringConvertible {
    let rawValue: String

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            rawValue = string
        } else if let int = try? container.decode(Int.self) {
            rawValue = String(int)
        } else if let int64 = try? container.decode(Int64.self) {
            rawValue = String(int64)
        } else {
            throw DecodingError.typeMismatch(
                FlexibleID.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected string or integer ID")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var description: String { rawValue }
}

struct YACLibrary: Identifiable, Hashable, Decodable, Sendable {
    let id: FlexibleID
    let name: String
    let uuid: String?
}

enum LibraryItem: Identifiable, Hashable, Decodable, Sendable {
    case folder(YACFolder)
    case comic(YACComic)

    var id: String {
        switch self {
        case .folder(let folder): "folder-\(folder.libraryID.rawValue)-\(folder.id.rawValue)"
        case .comic(let comic): "comic-\(comic.libraryID.rawValue)-\(comic.id.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .folder(let folder): folder.name
        case .comic(let comic): comic.displayTitle
        }
    }

    var coverHash: String? {
        switch self {
        case .folder(let folder): folder.firstComicHash.nilIfEmpty
        case .comic(let comic): comic.hash.nilIfEmpty
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "folder":
            self = .folder(try YACFolder(from: decoder))
        case "comic":
            self = .comic(try YACComic(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown item type \(type)")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
    }
}

struct YACFolder: Identifiable, Hashable, Decodable, Sendable {
    let id: FlexibleID
    let libraryID: FlexibleID
    let name: String
    let firstComicHash: String
    let numChildren: Int

    private enum CodingKeys: String, CodingKey {
        case id
        case libraryID = "library_id"
        case name = "folder_name"
        case firstComicHash = "first_comic_hash"
        case numChildren = "num_children"
    }
}

struct YACComic: Identifiable, Hashable, Codable, Sendable {
    let id: FlexibleID
    let libraryID: FlexibleID
    let parentID: FlexibleID?
    let fileName: String
    let hash: String
    let currentPage: Int
    let numPages: Int
    let read: Bool
    let title: String?
    let coverSizeRatio: Double?
    /// Missing on older servers; `nil` means unknown, not unopened.
    var hasBeenOpened: Bool? = nil
    /// Seconds since 1970, set by YACReader whenever progress is saved.
    var lastTimeOpened: Int64? = nil

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed! : fileName
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case libraryID = "library_id"
        case parentID = "parent_id"
        case fileName = "file_name"
        case hash
        case currentPage = "current_page"
        case numPages = "num_pages"
        case read
        case title
        case coverSizeRatio = "cover_size_ratio"
        case hasBeenOpened = "has_been_opened"
        case lastTimeOpened = "last_time_opened"
    }

    /// Reading state for badges. `sessionPage` is progress made in this app session (counted from 1),
    /// which is newer than this listing.
    func readingStatus(sessionPage: Int? = nil) -> ReadingStatus {
        let page = sessionPage ?? currentPage
        let finished = read || (numPages > 0 && page >= numPages)
        let started = sessionPage != nil || hasBeenOpened == true || currentPage > 1
        if finished { return .read }
        guard started, numPages > 0 else { return .unread }
        return .inProgress(page: min(max(page, 1), numPages), of: numPages)
    }
}

enum ReadingStatus: Equatable, Sendable {
    case unread
    case inProgress(page: Int, of: Int)
    case read

    var fraction: Double? {
        guard case .inProgress(let page, let total) = self, total > 0 else { return nil }
        return Double(page) / Double(total)
    }

    var label: String? {
        switch self {
        case .unread: nil
        case .inProgress(let page, let total): "Page \(page) of \(total)"
        case .read: "Read"
        }
    }
}

struct RemoteComicInfo: Equatable, Sendable {
    var libraryID: FlexibleID?
    var numPages: Int?
    var currentPage: Int?
    var previousComicID: FlexibleID?
    var nextComicID: FlexibleID?

    static func parse(_ text: String) -> RemoteComicInfo {
        var info = RemoteComicInfo()
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            switch key {
            case "libraryid":
                info.libraryID = FlexibleID(value)
            case "numpages":
                info.numPages = Int(value)
            case "currentpage":
                info.currentPage = Int(value)
            case "previouscomic":
                info.previousComicID = FlexibleID(value)
            case "nextcomic":
                info.nextComicID = FlexibleID(value)
            default:
                break
            }
        }
        return info
    }
}

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
