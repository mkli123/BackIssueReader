import SwiftUI

struct BrowserContentView: View {
    @ObservedObject var viewModel: BrowserViewModel
    /// Observed so badges follow pages read in open reader windows.
    @ObservedObject var repository: PageRepository
    let openComic: (YACComic) -> Void
    /// Nil when YACReader.app isn't installed.
    var openInYACReader: ((YACComic) -> Void)? = nil

    init(viewModel: BrowserViewModel, openComic: @escaping (YACComic) -> Void,
         openInYACReader: ((YACComic) -> Void)? = nil) {
        self.viewModel = viewModel
        self.repository = viewModel.repository
        self.openComic = openComic
        self.openInYACReader = openInYACReader
    }

    /// Continue Reading drops comics finished in this session without waiting for a refresh.
    private var visibleItems: [LibraryItem] {
        guard viewModel.isShowingContinueReading else { return viewModel.items }
        return viewModel.items.filter { item in
            guard case .comic(let comic) = item else { return true }
            return repository.readingStatus(of: comic, client: viewModel.client) != .read
        }
    }

    private func status(of item: LibraryItem) -> ReadingStatus? {
        guard case .comic(let comic) = item else { return nil }
        return repository.readingStatus(of: comic, client: viewModel.client)
    }

    private let columns = [
        GridItem(.adaptive(minimum: 156, maximum: 210), spacing: 20)
    ]

    var body: some View {
        VStack(spacing: 0) {
            if !viewModel.isShowingContinueReading {
                breadcrumb
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)

                Divider()
            }

            ZStack {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(visibleItems) { item in
                            LibraryItemTile(item: item, client: viewModel.client, status: status(of: item)) {
                                switch item {
                                case .folder(let folder):
                                    Task { await viewModel.openFolder(folder) }
                                case .comic(let comic):
                                    openComic(comic)
                                }
                            }
                            .contextMenu {
                                if case .comic(let comic) = item {
                                    Button("Read", systemImage: "book") { openComic(comic) }
                                    Button("Open in YACReader", systemImage: "arrow.up.forward.app") {
                                        openInYACReader?(comic)
                                    }
                                    .disabled(openInYACReader == nil)
                                    .help(openInYACReader == nil ? "YACReader isn't installed" : "Pages read in YACReader don't sync to the server")
                                }
                            }
                        }
                    }
                    .padding(20)
                }

                if viewModel.isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Loading library contents...")
                            .foregroundStyle(.secondary)
                    }
                } else if let error = viewModel.errorMessage {
                    ContentUnavailableView("Unable to Load", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if visibleItems.isEmpty {
                    if viewModel.isShowingContinueReading {
                        ContentUnavailableView("Nothing in Progress", systemImage: "book",
                                               description: Text("Comics you've started and not finished appear here."))
                    } else {
                        ContentUnavailableView("No Items", systemImage: "books.vertical", description: Text("This folder has no comics or subfolders."))
                    }
                }
            }
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 8) {
            Button("Root") {
                Task { await viewModel.goToTrailIndex(-1) }
            }
            .buttonStyle(.link)

            ForEach(Array(viewModel.folderTrail.enumerated()), id: \.element.id) { index, folder in
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .accessibilityHidden(true)
                Button(folder.name) {
                    Task { await viewModel.goToTrailIndex(index) }
                }
                .buttonStyle(.link)
            }

            Spacer()
        }
    }
}

struct LibraryItemTile: View {
    let item: LibraryItem
    let client: any YACReaderServing
    var status: ReadingStatus? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                cover

                Text(item.title)
                    .font(.callout)
                    .fontWeight(isFolder ? .medium : .regular)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)

                if case .folder(let folder) = item {
                    Text("\(folder.numChildren) items")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let label = status?.label {
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
        .accessibilityValue(status?.label ?? "")
    }

    /// A checkmark for finished comics, a bar along the cover's bottom edge for ones in progress.
    @ViewBuilder
    private var statusOverlay: some View {
        switch status {
        case .read:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        case .inProgress:
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.45))
                    Rectangle().fill(Color.accentColor)
                        .frame(width: proxy.size.width * (status?.fraction ?? 0))
                }
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity, alignment: .bottom)
        case .unread, nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var cover: some View {
        if isFolder {
            GeometryReader { proxy in
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.quaternary)
                    if let hash = item.coverHash {
                        CoverImageView(client: client, libraryID: libraryID, hash: hash, contentMode: .fill)
                            .opacity(0.72)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 17, weight: .semibold))
                        Text("Folder")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                    .padding(10)
                }
            }
            .aspectRatio(1.12, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            GeometryReader { proxy in
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.quaternary)
                    if let hash = item.coverHash {
                        CoverImageView(client: client, libraryID: libraryID, hash: hash, contentMode: .fit)
                    } else {
                        Image(systemName: itemIcon)
                            .font(.system(size: 42))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .overlay { statusOverlay }
            }
            .aspectRatio(0.68, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
        }
    }

    private var isFolder: Bool {
        if case .folder = item { true } else { false }
    }

    private var libraryID: FlexibleID {
        switch item {
        case .folder(let folder): folder.libraryID
        case .comic(let comic): comic.libraryID
        }
    }

    private var itemIcon: String {
        switch item {
        case .folder: "folder"
        case .comic: "book.closed"
        }
    }
}

struct CoverImageView: View {
    enum ContentMode {
        case fit
        case fill
    }

    let client: any YACReaderServing
    let libraryID: FlexibleID
    let hash: String
    var contentMode: ContentMode = .fit

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode == .fit ? .fit : .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else if failed {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: cacheKey) {
            await load()
        }
    }

    private var cacheKey: String {
        ImageCache.key("cover", client.cacheNamespace, libraryID.rawValue, hash)
    }

    @MainActor
    private func load() async {
        image = nil
        failed = false
        if let cached = ImageCache.shared.image(for: cacheKey) {
            image = cached
            return
        }
        do {
            let loaded = try await client.cover(libraryID: libraryID, hash: hash)
            try Task.checkCancellation()
            ImageCache.shared.set(loaded, for: cacheKey)
            image = loaded
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            failed = true
        }
    }
}
