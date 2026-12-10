import SwiftUI

@MainActor
final class BrowserViewModel: ObservableObject {
    enum Selection: Hashable {
        case continueReading
        case library(FlexibleID)
        case folder(FlexibleID, FlexibleID)
    }

    @Published var libraries: [YACLibrary] = []
    @Published var selected: Selection?
    @Published var items: [LibraryItem] = []
    @Published var folderTrail: [YACFolder] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var cacheSizeText = "0 KB"
    @Published var cacheMessage: String?
    private var currentLibraryID: FlexibleID?
    private var folderGeneration = 0
    private var libraryGeneration = 0
    private var folderTask: Task<[LibraryItem], Error>?
    private var libraryTask: Task<[YACLibrary], Error>?

    let client: any YACReaderServing
    let repository: PageRepository

    init(client: any YACReaderServing, repository: PageRepository = .shared) {
        self.client = client
        self.repository = repository
    }

    func loadLibraries() async {
        libraryGeneration += 1
        let generation = libraryGeneration
        let selectionGeneration = folderGeneration
        libraryTask?.cancel()
        let task = Task { try await client.libraries() }
        libraryTask = task
        isLoading = true
        errorMessage = nil
        defer {
            if generation == libraryGeneration, selectionGeneration == folderGeneration { isLoading = false }
        }
        do {
            let result = try await task.value
            guard generation == libraryGeneration, !Task.isCancelled else { return }
            libraries = result
            guard selectionGeneration == folderGeneration else { return }
            if selected == .continueReading {
                await showContinueReading()
            } else if let libraryID = currentLibraryID, libraries.contains(where: { $0.id == libraryID }) {
                let folderID = folderTrail.last?.id ?? YACReaderClient.rootFolderID
                await loadFolder(libraryID: libraryID, folderID: folderID)
            } else if let first = libraries.first {
                await selectLibrary(first)
            } else {
                selected = nil
                currentLibraryID = nil
                folderTrail = []
                items = []
            }
        } catch {
            guard generation == libraryGeneration, selectionGeneration == folderGeneration,
                  !error.isCancellation, !Task.isCancelled else { return }
            // Like a failed folder load: the message replaces the old tiles instead of being drawn over them.
            items = []
            errorMessage = error.yacReaderDisplayMessage
        }
    }

    func updateCacheSize() async {
        let size = await repository.store.formattedTotalSize()
        guard !Task.isCancelled else { return }
        cacheSizeText = size
    }

    func clearAllCachedPages() async {
        do {
            try await repository.removeAll()
            cacheMessage = "Local pages cleared"
        } catch {
            cacheMessage = error.localizedDescription
        }
        await updateCacheSize()
    }

    var isShowingContinueReading: Bool { selected == .continueReading }

    /// Comics opened and not finished in every library, most recently opened first.
    func showContinueReading() async {
        selected = .continueReading
        folderTrail = []
        let client = client
        let libraryIDs = libraries.map(\.id)
        await loadItems {
            try await Self.reading(in: libraryIDs, client: client).map(LibraryItem.comic)
        }
    }

    /// One unreachable library shouldn't hide the others; fails only when every library fails.
    nonisolated static func reading(in libraryIDs: [FlexibleID], client: any YACReaderServing) async throws -> [YACComic] {
        var comics: [YACComic] = []
        var firstError: Error?
        var succeeded = false
        try await withThrowingTaskGroup(of: Result<[YACComic], Error>.self) { group in
            for libraryID in libraryIDs {
                group.addTask {
                    do { return .success(try await client.reading(libraryID: libraryID)) } catch { return .failure(error) }
                }
            }
            for try await result in group {
                try Task.checkCancellation()
                switch result {
                case .success(let found): comics += found; succeeded = true
                case .failure(let error): firstError = firstError ?? error
                }
            }
        }
        if !succeeded, let firstError { throw firstError }
        return comics.sorted { ($0.lastTimeOpened ?? .min) > ($1.lastTimeOpened ?? .min) }
    }

    func selectLibrary(_ library: YACLibrary) async {
        currentLibraryID = library.id
        selected = .library(library.id)
        folderTrail = []
        await loadFolder(libraryID: library.id, folderID: YACReaderClient.rootFolderID)
    }

    func openFolder(_ folder: YACFolder) async {
        currentLibraryID = folder.libraryID
        selected = .folder(folder.libraryID, folder.id)
        folderTrail.append(folder)
        await loadFolder(libraryID: folder.libraryID, folderID: folder.id)
    }

    func goToTrailIndex(_ index: Int) async {
        if index < 0 {
            guard let libraryID = currentLibraryID else { return }
            folderTrail = []
            selected = .library(libraryID)
            await loadFolder(libraryID: libraryID, folderID: YACReaderClient.rootFolderID)
        } else {
            guard folderTrail.indices.contains(index) else { return }
            let folder = folderTrail[index]
            folderTrail = Array(folderTrail.prefix(index + 1))
            selected = .folder(folder.libraryID, folder.id)
            await loadFolder(libraryID: folder.libraryID, folderID: folder.id)
        }
    }

    func cancel() {
        folderGeneration += 1
        libraryGeneration += 1
        folderTask?.cancel()
        libraryTask?.cancel()
        isLoading = false
    }

    private func loadFolder(libraryID: FlexibleID, folderID: FlexibleID) async {
        let client = client
        await loadItems { try await client.folderContent(libraryID: libraryID, folderID: folderID) }
    }

    private func loadItems(_ operation: @escaping @Sendable () async throws -> [LibraryItem]) async {
        folderGeneration += 1
        let generation = folderGeneration
        folderTask?.cancel()
        let task = Task { try await operation() }
        folderTask = task
        items = []
        isLoading = true
        errorMessage = nil
        defer { if generation == folderGeneration { isLoading = false } }
        do {
            let result = try await task.value
            guard generation == folderGeneration, !Task.isCancelled else { return }
            items = result
        } catch {
            guard generation == folderGeneration, !error.isCancellation, !Task.isCancelled else { return }
            errorMessage = error.yacReaderDisplayMessage
        }
    }
}

struct BrowserShellView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var settingsStore: ServerSettingsStore
    @StateObject private var viewModel: BrowserViewModel
    @ObservedObject private var repository = PageRepository.shared
    @StateObject private var handoff = YACReaderHandoff()
    @State private var confirmDeleteCopies = false
    private let settings: ServerSettings

    init(settings: ServerSettings, client: YACReaderClient) {
        self.settings = settings
        _viewModel = StateObject(wrappedValue: BrowserViewModel(client: client))
    }

    private var selection: Binding<BrowserViewModel.Selection?> {
        Binding(get: { viewModel.selected }, set: { value in
            guard viewModel.selected != value else { return }
            switch value {
            case .continueReading:
                Task { await viewModel.showContinueReading() }
            case .library(let id):
                guard let library = viewModel.libraries.first(where: { $0.id == id }) else { return }
                Task { await viewModel.selectLibrary(library) }
            case .folder, nil:
                break
            }
        })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                Label("Continue Reading", systemImage: "book")
                    .tag(BrowserViewModel.Selection.continueReading)
                Section("Libraries") {
                    ForEach(viewModel.libraries) { library in
                        Label(library.name, systemImage: "books.vertical")
                            .tag(BrowserViewModel.Selection.library(library.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 320)
            .navigationTitle("YACReader")
        } detail: {
            BrowserContentView(viewModel: viewModel, openComic: { comic in
                openWindow(id: "reader", value: ReaderWindowContext(settings: settings, comic: comic))
            }, openInYACReader: handoff.isYACReaderInstalled ? { comic in
                handoff.open(comic, client: viewModel.client)
            } : nil)
            .navigationTitle(viewModel.isShowingContinueReading ? "Continue Reading" : viewModel.folderTrail.last?.name ?? "Library")
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        Task { await viewModel.loadLibraries() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    Menu {
                        Text("Local pages: \(viewModel.cacheSizeText)")
                        Button("Clear All Local Pages", systemImage: "trash") {
                            Task { await viewModel.clearAllCachedPages() }
                        }
                        .disabled(repository.isClearing)
                        Divider()
                        Button("Show YACReader Copies in Finder", systemImage: "folder") { handoff.showInFinder() }
                        Button("Delete YACReader Copies…", systemImage: "trash") { confirmDeleteCopies = true }
                        Divider()
                        Button("Disconnect", systemImage: "network.slash") { settingsStore.clear() }
                    } label: {
                        Label("Library Actions", systemImage: "ellipsis.circle")
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let job = handoff.job {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Preparing “\(job.title)” for YACReader")
                                .font(.callout)
                            ProgressView(value: Double(job.done), total: Double(max(job.total, 1)))
                            Text(job.total > 0 ? "\(job.done) of \(job.total) pages · reading there won't sync progress" : "Opening comic…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Button("Cancel") { handoff.cancel() }
                    }
                    .padding(10)
                    .background(.bar)
                } else if let error = handoff.errorMessage {
                    HStack {
                        Text(error).font(.callout).textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") { handoff.errorMessage = nil }
                    }
                    .padding(10)
                    .background(.bar)
                } else if let message = repository.storageError ?? viewModel.cacheMessage {
                    HStack {
                        Text(message).font(.callout).textSelection(.enabled)
                        Spacer()
                    }
                    .padding(10)
                    .background(.bar)
                }
            }
        }
        .confirmationDialog("Delete the comics saved for YACReader?", isPresented: $confirmDeleteCopies) {
            Button("Delete", role: .destructive) { handoff.removeAllCopies() }
        } message: {
            Text("This deletes Downloads/BackIssueReader: the .cbz files made for every comic opened in YACReader from here. Pages saved for the built-in reader stay.")
        }
        .task { await viewModel.loadLibraries() }
        .task(id: repository.revision) { await viewModel.updateCacheSize() }
        .onDisappear { viewModel.cancel() }
    }
}
