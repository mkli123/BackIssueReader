import SwiftUI

struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var announcedPages: [Int]?
    @StateObject private var viewModel: ReaderViewModel
    @ObservedObject private var repository: PageRepository
    @State private var controlsVisible = true
    @State private var hoveringControls = false
    @State private var keyboardControlsActive = false
    @State private var hideControlsTask: Task<Void, Never>?
    @FocusState private var readerFocused: Bool
    @FocusState private var controlsFocused: Bool
    private let comic: YACComic

    init(client: any YACReaderServing, comic: YACComic) {
        self.init(comic: comic, viewModel: ReaderViewModel(client: client, comic: comic))
    }

    init(comic: YACComic, viewModel: ReaderViewModel) {
        self.comic = comic
        _viewModel = StateObject(wrappedValue: viewModel)
        _repository = ObservedObject(wrappedValue: viewModel.repository)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            pageContent
                // One VoiceOver element for the spread: its label and page range, adjustable to turn pages.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(comic.displayTitle), \(pageAccessibilityValue)")
                .accessibilityValue(pageAccessibilityValue)
                .accessibilityAddTraits(.isImage)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: Task { await viewModel.goForward() }
                    case .decrement: Task { await viewModel.goBackward() }
                    @unknown default: break
                    }
                }
                .focusable()
                .focused($readerFocused)
                .focusEffectDisabled()
                .onKeyPress(.leftArrow) { navigate(left: true); return .handled }
                .onKeyPress(.rightArrow) { navigate(left: false); return .handled }
                .onKeyPress(.space) {
                    showControls()
                    Task { await viewModel.goForward() }
                    return .handled
                }
                .onKeyPress(.escape) { dismiss(); return .handled }
                .onKeyPress(.tab) {
                    showControls()
                    keyboardControlsActive = true
                    controlsFocused = true
                    return .handled
                }

            if viewModel.isLoading {
                ProgressView().controlSize(.large).tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if let error = viewModel.errorMessage ?? (!viewModel.isLoading && viewModel.pages.isEmpty ? "Load this page to continue reading." : nil) {
                VStack(spacing: 16) {
                    Label("Page Not Loaded", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text(error).multilineTextAlignment(.center).textSelection(.enabled)
                    Button("Retry") { Task { await viewModel.retry() } }
                        .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: 440)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Rectangle().fill(.clear).contentShape(Rectangle()).frame(height: 24)
                .onHover { if $0 { showControls() } }
                .accessibilityHidden(true)

            if controlsVisible || voiceOverEnabled {
                if #available(macOS 26, *) {
                    GlassEffectContainer(spacing: 8) { readerControls }
                } else {
                    readerControls
                }
            }
        }
        .navigationTitle(comic.displayTitle)
        .task {
            readerFocused = true
            await viewModel.open()
            scheduleControlsHide()
        }
        .task(id: [repository.revision, viewModel.pageCount]) { await viewModel.updateCacheStats() }
        .onChange(of: controlsFocused) { _, focused in
            if focused { showControls() } else { scheduleControlsHide() }
        }
        .onChange(of: viewModel.pages.map(\.index)) { _, new in
            // VoiceOver doesn't reread the focused page area when its label changes, so say the new pages.
            // Pages empty while the next spread loads; the first spread is read with the window.
            guard !new.isEmpty, new != announcedPages else { return }
            defer { announcedPages = new }
            guard voiceOverEnabled, announcedPages != nil else { return }
            AccessibilityNotification.Announcement(pageAccessibilityValue).post()
        }
        .onChange(of: viewModel.downloadMessage) { _, _ in showControls() }
        .onChange(of: viewModel.isDownloading) { _, _ in showControls() }
        .onDisappear {
            hideControlsTask?.cancel()
            viewModel.cancel()
        }
    }

    private var readerControls: some View {
        VStack(spacing: 8) {
            adaptiveToolbar
                .padding(10)
                .modifier(ReaderControlSurface(opaque: reduceTransparency))
                .onHover {
                    hoveringControls = $0
                    if $0 { showControls() } else { scheduleControlsHide() }
                }
            if viewModel.isDownloading {
                HStack {
                    ProgressView(value: Double(viewModel.downloadProgress), total: Double(viewModel.pageCount))
                        .frame(width: 120)
                    Text("Saving \(viewModel.downloadProgress)/\(viewModel.pageCount)").font(.caption.monospacedDigit())
                    Button("Stop") { viewModel.cancelDownload() }
                }
                .padding(8)
                .modifier(ReaderControlSurface(opaque: reduceTransparency))
            } else if let message = repository.storageError ?? viewModel.downloadMessage {
                Text(message)
                    .font(.callout)
                    .padding(8)
                    .modifier(ReaderControlSurface(opaque: reduceTransparency))
            }
        }
        .padding(12)
        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder
    private var pageContent: some View {
        if viewModel.fitMode == .width {
            GeometryReader { geometry in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(viewModel.pages) { page in
                            pageImage(page)
                                .frame(width: max(1, (geometry.size.width - CGFloat(max(0, viewModel.pages.count - 1)) * 8) / CGFloat(max(1, viewModel.pages.count))))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .id(viewModel.pages.map(\.index))
                .onTapGesture { keyboardControlsActive = false; readerFocused = true; showControls() }
            }
        } else {
            GeometryReader { geometry in
                let ratios = viewModel.pages.map { max(1, $0.image.size.width) / max(1, $0.image.size.height) }
                let contentWidth = max(1, geometry.size.width - 24 - CGFloat(max(0, ratios.count - 1)) * 10)
                let height = max(1, min(geometry.size.height - 24, contentWidth / max(0.01, ratios.reduce(0, +))))
                HStack(spacing: 10) {
                    ForEach(Array(viewModel.pages.enumerated()), id: \.element.id) { index, page in
                        pageImage(page)
                            .frame(width: height * ratios[index], height: height)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .overlay {
                HStack(spacing: 0) {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { navigate(left: true) }
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { navigate(left: false) }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private var pageAccessibilityValue: String {
        if viewModel.isLoading { return "Loading page \(viewModel.displayedPageRangeText)" }
        if viewModel.pages.isEmpty { return "Page \(viewModel.displayedPageRangeText) not loaded" }
        let indexes = viewModel.pages.map(\.index).sorted()
        let pages = indexes.count > 1 ? "Pages" : "Page"
        return "\(pages) \(viewModel.displayedPageRangeText)"
    }

    private func pageImage(_ page: DisplayedReaderPage) -> some View {
        Image(nsImage: page.image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .accessibilityLabel("Page \(page.index + 1)")
    }

    private var adaptiveToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                navigationControls
                Text(comic.displayTitle).font(.headline).lineLimit(1).frame(width: 180)
                layoutPicker
                fitPicker
                actionsMenu
                closeButton
            }
            .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 12) {
                navigationControls
                Spacer(minLength: 0)
                actionsMenu
                closeButton
            }
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .controlSize(.large)
    }

    private var navigationControls: some View {
        HStack(spacing: 12) {
            Button { Task { await viewModel.goBackward() } } label: {
                Label("Previous Page", systemImage: "chevron.left")
            }
            .disabled(!viewModel.canGoBackward)
            .help("Previous page")
            Text(viewModel.displayedPageRangeText)
                .font(.callout.monospacedDigit())
                .fixedSize()
                .accessibilityLabel("Page \(viewModel.displayedPageRangeText)")
            Button { Task { await viewModel.goForward() } } label: {
                Label("Next Page", systemImage: "chevron.right")
            }
            .disabled(!viewModel.canGoForward)
            .help("Next page")
        }
    }

    private var layoutPicker: some View {
        Picker("Page Layout", selection: $viewModel.pageLayout) {
            Label("Single Page", systemImage: "rectangle.portrait").tag(ReaderPageLayout.single)
            Label("Two Pages", systemImage: "rectangle.split.2x1").tag(ReaderPageLayout.double)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 110)
        .help("Single or two-page layout")
    }

    private var fitPicker: some View {
        Picker("Page Fit", selection: $viewModel.fitMode) {
            Label("Fit Page", systemImage: "arrow.down.right.and.arrow.up.left").tag(ReaderFitMode.page)
            Label("Fit Width", systemImage: "arrow.left.and.right").tag(ReaderFitMode.width)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 110)
        .help("Fit the whole page or scroll at full width")
    }

    private var actionsMenu: some View {
        Menu {
            Picker("Page Layout", selection: $viewModel.pageLayout) {
                Text("Single Page").tag(ReaderPageLayout.single)
                Text("Two Pages").tag(ReaderPageLayout.double)
            }
            Picker("Page Fit", selection: $viewModel.fitMode) {
                Text("Fit Page").tag(ReaderFitMode.page)
                Text("Fit Width").tag(ReaderFitMode.width)
            }
            Toggle("Shift Spreads by One Page", isOn: $viewModel.spreadsShifted)
                .disabled(viewModel.pageLayout == .single)
                .help("Pair pages 2–3, 4–5… instead of 1–2, 3–4… for this comic")
            Toggle("Manga (Right to Left)", isOn: $viewModel.mangaMode)
            Divider()
            Button("Save Comic Locally", systemImage: "arrow.down.circle") {
                Task { await viewModel.downloadComic() }
            }
            .disabled(viewModel.isDownloading || repository.isClearing || viewModel.cachedPageCount >= viewModel.pageCount)
            Button("Clear This Comic", systemImage: "trash") { Task { await viewModel.clearLocalComic() } }
                .disabled(repository.isClearing || viewModel.cachedPageCount == 0 && !viewModel.isDownloading)
            Text("\(viewModel.cachedPageCount)/\(viewModel.pageCount) pages saved")
            Text("All local pages: \(viewModel.localSizeText)")
        } label: {
            Label("Reading Options", systemImage: "ellipsis.circle")
        }
        .focused($controlsFocused)
        .help("Reading options and local storage")
    }

    private var closeButton: some View {
        Button { dismiss() } label: { Label("Close Reader", systemImage: "xmark") }
            .help("Close reader")
    }

    private func navigate(left: Bool) {
        keyboardControlsActive = false
        readerFocused = true
        showControls()
        Task { if left { await viewModel.leftArrow() } else { await viewModel.rightArrow() } }
    }

    private func showControls() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { controlsVisible = true }
        scheduleControlsHide()
    }

    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        guard !hoveringControls, !controlsFocused, !keyboardControlsActive, !voiceOverEnabled else { return }
        hideControlsTask = Task {
            do { try await Task.sleep(for: .seconds(2.4)) } catch { return }
            guard !Task.isCancelled, !hoveringControls, !controlsFocused, !keyboardControlsActive else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { controlsVisible = false }
        }
    }
}

private struct ReaderControlSurface: ViewModifier {
    let opaque: Bool
    func body(content: Content) -> some View {
        if opaque {
            content.background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}
