import SwiftUI

// MARK: - 卡片（焦点放大描边）

struct CardCell: View {
    let card: Card
    var isFocused: Bool = false
    var progressText: String = ""
    var progressFraction: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedImage(urlString: card.pic)
                .aspectRatio(3 / 4, contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor, lineWidth: isFocused ? 4 : 0)
                )
                .overlay(alignment: .bottomTrailing) {
                    if !card.duration.isEmpty {
                        Text(card.duration)
                            .font(.caption2).fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.black.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .shadow(color: .black.opacity(isFocused ? 0.6 : 0), radius: 12, y: 6)
            if progressFraction > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.25))
                        Capsule().fill(Color.accentColor)
                            .frame(width: geo.size.width * progressFraction)
                    }
                }
                .frame(height: 4)
            }
            Text(card.title).font(.subheadline).lineLimit(2)
            if !progressText.isEmpty {
                Text(progressText).font(.caption).foregroundColor(.accentColor).lineLimit(1)
            } else if !card.remarks.isEmpty {
                Text(card.remarks).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            if !card.sourceName.isEmpty {
                Text(card.sourceName).font(.caption2).foregroundColor(.secondary).lineLimit(1)
            }
        }
        .scaleEffect(isFocused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

struct CardGrid: View {
    let cards: [Card]
    var onReachEnd: (() -> Void)? = nil
    var onFocusCard: ((Card) -> Void)? = nil
    var autoFocusFirst: Bool = false
    @State private var posterCard: Card?
    @FocusState private var focusedID: String?

    private var columns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: 220), spacing: 24)]
        #else
        [GridItem(.adaptive(minimum: 110), spacing: 12)]
        #endif
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(cards) { card in
                    NavigationLink(value: card) {
                        CardCell(card: card, isFocused: focusedID == card.id)
                    }
                    .buttonStyle(.plain)
                    .focused($focusedID, equals: card.id)
                    #if os(iOS)
                    .contextMenu {
                        Button { posterCard = card } label: {
                            Label("全屏看海报", systemImage: "photo")
                        }
                    }
                    #endif
                    .onAppear {
                        if card.id == cards.last?.id { onReachEnd?() }
                    }
                }
            }
            .padding()
        }
        .onChange(of: focusedID) { _, new in
            if let new, let card = cards.first(where: { $0.id == new }) {
                onFocusCard?(card)
            }
        }
        #if os(tvOS)
        .defaultFocus($focusedID, autoFocusFirst ? cards.first?.id : nil)
        #endif
        .fullScreenCover(item: $posterCard) { card in
            PosterViewer(title: card.title, urlString: card.pic)
        }
    }
}

// 首页横排：一行海报横滑，焦点回调给舞台背景
struct CardRow: View {
    let title: String
    let cards: [Card]
    var progressText: (Card) -> String = { _ in "" }
    var progressFraction: (Card) -> Double = { _ in 0 }
    var onFocusCard: ((Card) -> Void)? = nil
    @FocusState private var focusedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(cards) { card in
                        NavigationLink(value: card) {
                            CardCell(card: card, isFocused: focusedID == card.id,
                                     progressText: progressText(card),
                                     progressFraction: progressFraction(card))
                                .frame(width: cardWidth)
                        }
                        .buttonStyle(.plain)
                        .focused($focusedID, equals: card.id)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
        }
        .onChange(of: focusedID) { _, new in
            if let new, let card = cards.first(where: { $0.id == new }) {
                onFocusCard?(card)
            }
        }
    }

    private var cardWidth: CGFloat {
        #if os(tvOS)
        200
        #else
        120
        #endif
    }
}

// MARK: - 加载 / 错误状态（常驻可聚焦按钮，tvOS 焦点有落点，返回不退桌面）

struct LoadingStateView: View {
    let stage: String
    var elapsed: Int = 0
    var onCancel: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: String?

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                #if os(tvOS)
                .controlSize(.large)
                #endif
            Text(stage).foregroundColor(.secondary)
            if elapsed >= 3 {
                Text("已等待 \(elapsed) 秒").font(.caption).foregroundColor(.secondary)
            }
            HStack(spacing: 16) {
                Button("返回") { dismiss() }
                    .focused($focus, equals: "back")
                if let onCancel {
                    Button("取消加载") { onCancel() }
                }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .onAppear {
            #if os(tvOS)
            focus = "back"
            #endif
        }
    }
}

struct ErrorStateView: View {
    let text: String
    var onRetry: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray").font(.largeTitle).foregroundColor(.secondary)
            Text(text).foregroundColor(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 16) {
                if let onRetry {
                    Button("重试") { onRetry() }
                        .focused($focus, equals: "retry")
                }
                Button("返回") { dismiss() }
                    .focused($focus, equals: "back")
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .onAppear {
            #if os(tvOS)
            focus = onRetry != nil ? "retry" : "back"
            #endif
        }
    }
}

// MARK: - 源浏览（分类 + 列表 + 翻页）

struct SourceBrowseView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let source: ImportedSource
    @State private var tabs: [SourceTab] = []
    @State private var selectedTab: SourceTab?
    @State private var cards: [Card] = []
    @State private var page = 1
    @State private var loading = false
    @State private var stage = ""
    @State private var elapsed = 0
    @State private var errorText = ""
    @State private var liveCards: [Card] = []
    @State private var generation = 0
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            if source.kind == .live {
                if loading && liveCards.isEmpty {
                    LoadingStateView(stage: stage, elapsed: elapsed, onCancel: cancelLoad)
                } else if liveCards.isEmpty {
                    ErrorStateView(text: errorText.isEmpty ? "暂无频道" : errorText,
                                   onRetry: { startInitialLoad(force: true) })
                } else {
                    CardGrid(cards: liveCards, autoFocusFirst: true)
                }
            } else {
                if !tabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(tabs) { tab in
                                Button(tab.name) { select(tab) }
                                    .buttonStyle(.bordered)
                                    .tint(selectedTab == tab ? .accentColor : .secondary)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }
                if loading && cards.isEmpty {
                    LoadingStateView(stage: stage, elapsed: elapsed, onCancel: cancelLoad)
                } else if cards.isEmpty {
                    ErrorStateView(text: errorText.isEmpty ? "暂无内容" : errorText,
                                   onRetry: { startInitialLoad(force: true) })
                } else {
                    CardGrid(cards: cards, onReachEnd: { loadMore() }, autoFocusFirst: true)
                    if loading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(stage).font(.caption).foregroundColor(.secondary)
                        }
                        .padding(8)
                    }
                }
            }
        }
        .navigationTitle(source.name)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .task(id: loading) {
            guard loading else { return }
            elapsed = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                elapsed += 1
            }
        }
        .onAppear {
            if tabs.isEmpty && liveCards.isEmpty && loadTask == nil {
                startInitialLoad(force: false)
            }
        }
        .onDisappear { cancelLoad() }
    }

    private func cancelLoad() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        loading = false
    }

    private func startInitialLoad(force: Bool) {
        loadTask?.cancel()
        generation += 1
        let gen = generation
        loadTask = Task { await initialLoad(force: force, gen: gen) }
    }

    private func initialLoad(force: Bool, gen: Int) async {
        if !force && (!tabs.isEmpty || !liveCards.isEmpty) { return }
        loading = true
        errorText = ""
        defer { if gen == generation { loading = false } }
        do {
            switch source.kind {
            case .cms:
                stage = "正在读分类…"
                tabs = try await CMSClient(source: source).tabs()
            case .xptvJS:
                stage = "正在下载源、读分类…"
                tabs = try await XPTVEngine.shared.tabs(for: source)
            case .live:
                stage = "正在加载频道…"
                let text = try await Net.getText(source.url, timeout: 20)
                guard gen == generation, !Task.isCancelled else { return }
                liveCards = LiveParser.channels(from: text, source: source)
                if liveCards.isEmpty { errorText = "这个直播源里没解析到频道，地址可能不对" }
                return
            case .unsupported:
                errorText = source.unsupportedReason
                return
            }
            guard gen == generation, !Task.isCancelled else { return }
            guard let first = tabs.first else {
                errorText = "这个源没返回分类，可能被站方拦截或节点不通，换个节点再重试"
                return
            }
            // 串行 await 第一页，不再另起 Task，避免 loading 状态竞态
            selectedTab = first
            page = 1
            cards = []
            await loadPage(reset: true, gen: gen)
        } catch {
            guard gen == generation, !Task.isCancelled else { return }
            errorText = "加载失败（\(stage)）：\(Net.friendlyError(error))"
        }
    }

    private func select(_ tab: SourceTab) {
        loadTask?.cancel()
        generation += 1
        let gen = generation
        selectedTab = tab
        page = 1
        cards = []
        errorText = ""
        loading = true
        loadTask = Task {
            await loadPage(reset: true, gen: gen)
            if gen == generation { loading = false }
        }
    }

    private func loadMore() {
        guard !loading, selectedTab != nil else { return }
        page += 1
        generation += 1
        let gen = generation
        loading = true
        loadTask = Task {
            await loadPage(reset: false, gen: gen)
            if gen == generation { loading = false }
        }
    }

    private func loadPage(reset: Bool, gen: Int) async {
        guard let tab = selectedTab else { return }
        stage = reset ? "正在加载列表…" : "正在加载下一页…"
        do {
            let got: [Card]
            switch source.kind {
            case .cms:
                got = try await CMSClient(source: source).cards(tab: tab, page: page)
            case .xptvJS:
                got = try await XPTVEngine.shared.cards(source: source, tab: tab, page: page)
            default:
                got = []
            }
            guard gen == generation, !Task.isCancelled else { return }
            if reset {
                cards = got
                if got.isEmpty {
                    errorText = "这一分类没返回内容，可能被站方拦截或节点不通"
                }
            } else {
                let seen = Set(cards.map { $0.id })
                cards.append(contentsOf: got.filter { !seen.contains($0.id) })
                if got.isEmpty { page = max(1, page - 1) }
            }
            if !got.isEmpty { errorText = "" }
        } catch {
            guard gen == generation, !Task.isCancelled else { return }
            if reset {
                errorText = "加载列表失败：\(Net.friendlyError(error))"
            } else {
                page = max(1, page - 1)
            }
        }
    }
}

// MARK: - 详情（选集）

struct CardDetailView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let card: Card
    @State private var groups: [TrackGroup] = []
    @State private var loading = false
    @State private var errorText = ""
    @State private var playing: PlayTarget?
    @State private var showPoster = false

    struct PlayTarget: Identifiable {
        var id = UUID()
        var title: String
        var info: PlayInfo
        var trackName: String = ""
        var fallbackProvider: (() async -> (label: String, info: PlayInfo)?)? = nil
    }

    // 备用线路队列（同集名、其他线路），播放失败时依次取
    final class FallbackBox {
        var tracks: [Track]
        let source: ImportedSource
        init(tracks: [Track], source: ImportedSource) {
            self.tracks = tracks
            self.source = source
        }
        func next() async -> (label: String, info: PlayInfo)? {
            while !tracks.isEmpty {
                let track = tracks.removeFirst()
                do {
                    let info: PlayInfo
                    if !track.directURL.isEmpty {
                        info = PlayInfo(urls: [track.directURL])
                    } else {
                        info = try await XPTVEngine.shared.playinfo(source: source, track: track)
                    }
                    if !info.urls.isEmpty { return (label: track.name, info: info) }
                } catch {
                    continue
                }
            }
            return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    Button {
                        showPoster = true
                    } label: {
                        CachedImage(urlString: card.pic)
                            .aspectRatio(3 / 4, contentMode: .fill)
                            .frame(width: 130)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption)
                                    .padding(6)
                                    .background(Circle().fill(.black.opacity(0.5)))
                                    .foregroundColor(.white)
                                    .padding(6)
                            }
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(card.title).font(.headline)
                        if !card.remarks.isEmpty {
                            Text(card.remarks).font(.subheadline).foregroundColor(.secondary)
                        }
                        Text(card.sourceName).font(.caption).foregroundColor(.secondary)
                        Button {
                            store.toggleFavorite(card)
                        } label: {
                            Label(store.isFavorite(card) ? "已收藏" : "收藏",
                                  systemImage: store.isFavorite(card) ? "star.fill" : "star")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if loading && groups.isEmpty {
                    LoadingStateView(stage: "正在加载线路…")
                        .frame(minHeight: 200)
                }
                if !errorText.isEmpty && groups.isEmpty && !loading {
                    ErrorStateView(text: errorText, onRetry: { Task { await load(force: true) } })
                        .frame(minHeight: 200)
                } else if !errorText.isEmpty {
                    Text(errorText).foregroundColor(.red)
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title).font(.subheadline).bold()
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 10)], spacing: 10) {
                            ForEach(group.tracks) { track in
                                Button(track.name) { Task { await play(track, in: group) } }
                                    .buttonStyle(.bordered)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("详情")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .task { await load() }
        .navigationDestination(item: $playing) { target in
            PlayerScreen(title: target.title, playInfo: target.info,
                         resumeSeconds: store.resumePosition(cardID: card.id, trackName: target.trackName),
                         onProgress: { seconds, duration in
                             store.saveResumePosition(cardID: card.id, trackName: target.trackName,
                                                      seconds: seconds, duration: duration)
                         },
                         fallbackProvider: target.fallbackProvider)
        }
        .fullScreenCover(isPresented: $showPoster) {
            PosterViewer(title: card.title, urlString: card.pic)
        }
    }

    private func load(force: Bool = false) async {
        if !force && !groups.isEmpty { return }
        guard let source = store.source(byID: card.sourceID) else {
            errorText = "源已被删除，无法打开"
            return
        }
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            switch source.kind {
            case .cms:
                groups = try await CMSClient(source: source).tracks(card: card)
            case .xptvJS:
                groups = try await XPTVEngine.shared.tracks(source: source, card: card)
            case .live:
                let url = "\(JSONHelper.dict(card.extJSON)["url"] ?? card.vodID)"
                groups = [TrackGroup(title: "直播", tracks: [Track(name: "播放", directURL: url)])]
            case .unsupported:
                errorText = source.unsupportedReason
            }
            if groups.isEmpty && errorText.isEmpty {
                errorText = "没有找到播放线路，可能被站方拦截或节点不通"
            }
        } catch {
            errorText = "加载线路失败：\(Net.friendlyError(error))"
        }
    }

    private func play(_ track: Track, in group: TrackGroup) async {
        guard let source = store.source(byID: card.sourceID) else { return }
        loading = true
        defer { loading = false }
        do {
            let info: PlayInfo
            if !track.directURL.isEmpty {
                info = PlayInfo(urls: [track.directURL])
            } else {
                info = try await XPTVEngine.shared.playinfo(source: source, track: track)
            }
            if info.urls.isEmpty {
                errorText = "没有拿到播放地址，换一条线路试试"
                return
            }
            // 同一集在其他线路的备用地址，播放失败自动换
            let fallbacks = groups
                .filter { $0.title != group.title }
                .flatMap { $0.tracks }
                .filter { $0.name == track.name }
            let box = FallbackBox(tracks: fallbacks, source: source)
            store.recordHistory(card, trackName: track.name)
            playing = PlayTarget(title: "\(card.title) \(track.name)", info: info,
                                 trackName: track.name,
                                 fallbackProvider: fallbacks.isEmpty ? nil : { await box.next() })
        } catch {
            errorText = "取播放地址失败：\(Net.friendlyError(error))"
        }
    }
}
