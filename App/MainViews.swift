import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: Store
    @State private var homePath = NavigationPath()
    @State private var searchPath = NavigationPath()
    @State private var favPath = NavigationPath()
    @State private var historyPath = NavigationPath()

    var body: some View {
        TabView {
            NavigationStack(path: $homePath) {
                HomeView()
                    .navigationDestination(for: Card.self) { CardDetailView(card: $0) }
                    .navigationDestination(for: ImportedSource.self) { SourceBrowseView(source: $0) }
            }
            .tabItem { Label("首页", systemImage: "house") }

            NavigationStack(path: $searchPath) {
                SearchView()
                    .navigationDestination(for: Card.self) { CardDetailView(card: $0) }
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }

            NavigationStack(path: $favPath) {
                SavedListView(title: "收藏", items: store.favorites)
                    .navigationDestination(for: Card.self) { CardDetailView(card: $0) }
            }
            .tabItem { Label("收藏", systemImage: "star") }

            NavigationStack(path: $historyPath) {
                SavedListView(title: "历史", items: store.history, showClear: true)
                    .navigationDestination(for: Card.self) { CardDetailView(card: $0) }
            }
            .tabItem { Label("历史", systemImage: "clock") }

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .task { await autoRefreshWarehouses() }
    }

    // 启动时自动刷新超过 24 小时没刷的仓库
    private func autoRefreshWarehouses() async {
        for warehouse in store.warehouses {
            if let last = warehouse.lastRefresh, Date().timeIntervalSince(last) < 24 * 3600 {
                continue
            }
            if let result = try? await Importer.refreshWarehouse(warehouse) {
                store.addSources(result.sources)
                if let i = store.warehouses.firstIndex(where: { $0.id == warehouse.id }) {
                    store.warehouses[i].lastRefresh = Date()
                }
            }
        }
        store.persistWarehouses()
    }
}

// MARK: - 首页：内容优先（舞台 + 继续观看 + 每源一排 + 全部源）

struct HomeView: View {
    @EnvironmentObject var store: Store
    @State private var stageCard: Card?
    @State private var rows: [String: [Card]] = [:]
    @State private var rowErrors: [String: String] = [:]
    @State private var loadingRows = false

    private var usable: [ImportedSource] { store.sources.filter { $0.kind != .unsupported } }
    private var grey: [ImportedSource] { store.sources.filter { $0.kind == .unsupported } }
    // 首页横排最多拉前 8 个源，避免一打开全源并发把电视拖死；其余在「全部源」里点
    private var rowSources: [ImportedSource] {
        Array(usable.filter { $0.kind == .cms || $0.kind == .xptvJS }.prefix(8))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if store.sources.isEmpty {
                    emptyHome
                } else {
                    stage
                    if !store.history.isEmpty {
                        CardRow(title: "继续观看",
                                cards: Array(store.history.prefix(12)).map { $0.asCard },
                                progressText: { card in
                                    guard let item = store.history.first(where: { $0.id == card.id })
                                    else { return "" }
                                    return store.progressText(for: item)
                                },
                                progressFraction: { card in
                                    guard let item = store.history.first(where: { $0.id == card.id })
                                    else { return 0 }
                                    return store.progressFraction(for: item)
                                },
                                onFocusCard: { stageCard = $0 })
                    }
                    ForEach(rowSources) { source in
                        if let cards = rows[source.id], !cards.isEmpty {
                            CardRow(title: source.name, cards: cards,
                                    onFocusCard: { stageCard = $0 })
                        } else if loadingRows {
                            rowPlaceholder(title: source.name, text: "加载中…")
                        } else if let err = rowErrors[source.id] {
                            rowPlaceholder(title: source.name, text: err)
                        }
                    }
                    allSources
                }
            }
            .padding(.vertical)
        }
        .navigationTitle("奇影")
        .task(id: rowSources.map { $0.id }.joined(separator: ",")) {
            await loadRows()
        }
        .onAppear {
            if stageCard == nil {
                stageCard = store.history.first?.asCard
            }
        }
    }

    private var emptyHome: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.largeTitle).foregroundColor(.secondary)
            Text("还没有源").font(.headline)
            Text("去「设置」里导入你的订阅或仓库地址，\n电视上可以用手机扫码导入，不用打长地址。\n软件本身不带任何源。")
                .foregroundColor(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    // 舞台：上半屏随焦点换背景大图 + 片名
    @ViewBuilder
    private var stage: some View {
        if let card = stageCard {
            ZStack(alignment: .bottomLeading) {
                CachedImage(urlString: card.pic)
                    .frame(maxWidth: .infinity)
                    .frame(height: stageHeight)
                    .clipped()
                    .blur(radius: 2)
                LinearGradient(colors: [.clear, .black.opacity(0.85)],
                               startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 6) {
                    Text(card.title)
                        .font(.title2).bold().foregroundColor(.white).lineLimit(2)
                    HStack(spacing: 10) {
                        if !card.sourceName.isEmpty {
                            Text(card.sourceName)
                        }
                        if !card.remarks.isEmpty {
                            Text(card.remarks).lineLimit(1)
                        }
                        if !card.duration.isEmpty {
                            Text(card.duration)
                        }
                    }
                    .font(.subheadline).foregroundColor(.white.opacity(0.8))
                }
                .padding()
            }
            .frame(height: stageHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
            .animation(.easeInOut(duration: 0.25), value: card.id)
        }
    }

    private var stageHeight: CGFloat {
        #if os(tvOS)
        360
        #else
        220
        #endif
    }

    private func rowPlaceholder(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).padding(.horizontal)
            HStack(spacing: 10) {
                if text == "加载中…" { ProgressView() }
                Text(text).foregroundColor(.secondary).font(.subheadline)
            }
            .padding(.horizontal)
            .frame(height: 60)
        }
    }

    private var allSources: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("全部源").font(.headline).padding(.horizontal)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                ForEach(usable) { source in
                    NavigationLink(value: source) {
                        HStack {
                            Image(systemName: icon(for: source.kind))
                            VStack(alignment: .leading) {
                                Text(source.name).lineLimit(1)
                                if !source.group.isEmpty {
                                    Text(source.group).font(.caption)
                                        .foregroundColor(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            Text(kindName(source.kind)).font(.caption).foregroundColor(.secondary)
                        }
                        .padding()
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            if !grey.isEmpty {
                Text("苹果跑不了的源（标灰）").font(.subheadline)
                    .foregroundColor(.secondary).padding(.horizontal)
                ForEach(grey) { source in
                    HStack {
                        Image(systemName: "nosign").foregroundColor(.secondary)
                        VStack(alignment: .leading) {
                            Text(source.name).foregroundColor(.secondary)
                            Text(source.unsupportedReason).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private func loadRows() async {
        let targets = rowSources.filter { rows[$0.id] == nil }
        guard !targets.isEmpty else { return }
        loadingRows = true
        defer { loadingRows = false }
        await withTaskGroup(of: (String, [Card], String).self) { group in
            for source in targets {
                group.addTask {
                    do {
                        let tabs: [SourceTab]
                        switch source.kind {
                        case .cms:
                            tabs = try await CMSClient(source: source).tabs()
                        case .xptvJS:
                            tabs = try await XPTVEngine.shared.tabs(for: source)
                        default:
                            return (source.id, [], "")
                        }
                        guard let first = tabs.first else {
                            return (source.id, [], "没返回分类，点下面源名进去看")
                        }
                        let cards: [Card]
                        switch source.kind {
                        case .cms:
                            cards = try await CMSClient(source: source).cards(tab: first, page: 1)
                        case .xptvJS:
                            cards = try await XPTVEngine.shared.cards(source: source, tab: first, page: 1)
                        default:
                            cards = []
                        }
                        return (source.id, Array(cards.prefix(15)),
                                cards.isEmpty ? "暂时没内容，点下面源名进去看" : "")
                    } catch {
                        return (source.id, [], "加载失败：\(Net.friendlyError(error))")
                    }
                }
            }
            for await (id, cards, err) in group {
                if !cards.isEmpty {
                    rows[id] = cards
                    if stageCard == nil { stageCard = cards.first }
                } else if !err.isEmpty {
                    rowErrors[id] = err
                }
            }
        }
    }

    private func icon(for kind: SourceKind) -> String {
        switch kind {
        case .cms: return "server.rack"
        case .xptvJS: return "curlybraces"
        case .live: return "tv"
        case .unsupported: return "nosign"
        }
    }

    private func kindName(_ kind: SourceKind) -> String {
        switch kind {
        case .cms: return "CMS"
        case .xptvJS: return "JS源"
        case .live: return "直播"
        case .unsupported: return "不支持"
        }
    }
}

struct SearchView: View {
    @EnvironmentObject var store: Store
    @State private var keyword = ""
    @State private var results: [Card] = []
    @State private var searching = false
    @State private var status = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("输入片名，聚合所有源搜索", text: $keyword)
                    #if os(iOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .onSubmit { Task { await search() } }
                Button("搜索") { Task { await search() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(keyword.isEmpty || searching)
            }
            .padding()
            if searching {
                HStack { ProgressView(); Text(status).foregroundColor(.secondary) }
                    .padding(.bottom, 8)
            }
            if results.isEmpty && !searching {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.largeTitle).foregroundColor(.secondary)
                    Text(status.isEmpty ? "在所有可用源里一起搜" : status)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CardGrid(cards: results, autoFocusFirst: true)
            }
        }
        .navigationTitle("搜索")
    }

    private func search() async {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        searching = true
        results = []
        status = "搜索中…"
        defer { searching = false }
        let targets = store.sources.filter { $0.kind == .cms || $0.kind == .xptvJS }
        if targets.isEmpty {
            status = "还没有可搜索的源，先去设置导入"
            return
        }
        await withTaskGroup(of: [Card].self) { group in
            for source in targets {
                group.addTask {
                    do {
                        switch source.kind {
                        case .cms:
                            return try await CMSClient(source: source).search(kw)
                        case .xptvJS:
                            return try await XPTVEngine.shared.search(source: source, keyword: kw)
                        default:
                            return []
                        }
                    } catch {
                        return []
                    }
                }
            }
            for await got in group {
                let seen = Set(results.map { $0.id })
                results.append(contentsOf: got.filter { !seen.contains($0.id) })
                status = "已找到 \(results.count) 条"
            }
        }
        status = results.isEmpty ? "没搜到，换个关键词试试" : "共 \(results.count) 条"
    }
}

struct SavedListView: View {
    @EnvironmentObject var store: Store
    let title: String
    let items: [SavedItem]
    var showClear: Bool = false

    var body: some View {
        Group {
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tray").font(.largeTitle).foregroundColor(.secondary)
                    Text("暂无\(title)").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CardGrid(cards: items.map { $0.asCard }, autoFocusFirst: true)
            }
        }
        .navigationTitle(title)
        .toolbar {
            if showClear && !items.isEmpty {
                Button("清空") { store.clearHistory() }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @State private var importText = ""
    @State private var importName = ""
    @State private var busy = false
    @State private var message = ""
    @State private var lastDetails: [ImportDetail] = []
    @StateObject private var importServer = LocalImportServer()

    var body: some View {
        List {
            Section("手机扫码导入（电视不用打字）") {
                if importServer.running {
                    HStack(alignment: .center, spacing: 20) {
                        QRCodeView(urlString: importServer.urlString)
                            .frame(width: 180, height: 180)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("手机连家里 Wi-Fi，扫码打开网页，粘贴订阅地址提交，电视自动导入。")
                            Text(importServer.urlString.isEmpty
                                 ? "没取到局域网地址，请确认电视连着家里 Wi-Fi"
                                 : importServer.urlString)
                                .font(.footnote).foregroundColor(.secondary)
                        }
                    }
                    Button("关闭扫码导入") { importServer.stop() }
                } else {
                    Button("打开扫码导入") { startServer() }
                    Text("只在家里局域网开一个临时网页，关掉就没了。")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }

            Section("手动导入源 / 仓库") {
                TextField("名称（可不填）", text: $importName)
                TextField("粘贴地址：订阅 / 多仓 / TVBox配置 / CMS接口 / 直播m3u", text: $importText)
                    .autocorrectionDisabled()
                Button(busy ? "导入中…" : "导入") {
                    Task { await doImport(text: importText, name: importName) }
                }
                .disabled(importText.isEmpty || busy)
                if !message.isEmpty {
                    Text(message).font(.footnote).foregroundColor(.secondary)
                }
                Text("软件是空壳，不内置任何源；地址只存在你自己设备上。")
                    .font(.footnote).foregroundColor(.secondary)
            }

            if !lastDetails.isEmpty {
                Section("上次导入明细（\(lastDetails.filter { $0.ok }.count) 成功 / \(lastDetails.filter { !$0.ok }.count) 失败）") {
                    ForEach(lastDetails) { detail in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: detail.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(detail.ok ? .green : .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(detail.name) · \(detail.kindName)")
                                if !detail.reason.isEmpty {
                                    Text(detail.reason).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if !store.warehouses.isEmpty {
                Section("仓库（自动获取）") {
                    ForEach(store.warehouses) { warehouse in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(warehouse.name)
                            Text(warehouse.url).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            Text(warehouse.lastRefresh.map { "上次刷新：\(Self.dateText($0))" } ?? "还没刷新过")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .onDelete { idx in
                        store.warehouses.remove(atOffsets: idx)
                        store.persistWarehouses()
                    }
                    Button(busy ? "刷新中…" : "立即刷新全部仓库") { Task { await refreshAll() } }
                        .disabled(busy)
                }
            }

            Section("已导入的源（\(store.sources.count)）") {
                ForEach(store.sources) { source in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name)
                            .foregroundColor(source.kind == .unsupported ? .secondary : .primary)
                        Text(source.url).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                }
                .onDelete { idx in
                    store.sources.remove(atOffsets: idx)
                    store.persistSources()
                }
            }

            Section("说明") {
                Text("播放只支持 m3u8 / mp4；mkv、flv 等格式会标明播不了。")
                Text("TVBox 仓里的 Java 爬虫源（csp_）苹果系统跑不了，会标灰，不会假装能播。")
                Text("免费签名 7 天过期，靠 AltStore / atvloadly 自动续签。")
            }
            .font(.footnote)
            .foregroundColor(.secondary)
        }
        .navigationTitle("设置")
        .onDisappear { importServer.stop() }
    }

    private static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }

    private func startServer() {
        importServer.onImport = { name, url in
            Task { @MainActor in
                await doImport(text: url, name: name)
            }
        }
        importServer.start()
    }

    private func doImport(text: String, name: String) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await Importer.importURL(text, group: name)
            store.addSources(result.sources)
            lastDetails = result.details
            if !result.warehouses.isEmpty {
                for w in result.warehouses where !store.warehouses.contains(where: { $0.url == w.url }) {
                    store.warehouses.append(w)
                }
                store.persistWarehouses()
                await refreshAll()
            }
            message = result.message + "，已导入源 \(result.sources.count) 个"
            importText = ""
            importName = ""
        } catch {
            message = "导入失败：\(Net.friendlyError(error))。检查地址对不对、节点通不通"
            lastDetails = [ImportDetail(name: name.isEmpty ? "导入地址" : name,
                                        kindName: "地址", ok: false,
                                        reason: Net.friendlyError(error))]
        }
    }

    private func refreshAll() async {
        busy = true
        defer { busy = false }
        var total = 0
        var details: [ImportDetail] = []
        for warehouse in store.warehouses {
            if let result = try? await Importer.refreshWarehouse(warehouse) {
                store.addSources(result.sources)
                total += result.sources.count
                details.append(contentsOf: result.details)
                if let i = store.warehouses.firstIndex(where: { $0.id == warehouse.id }) {
                    store.warehouses[i].lastRefresh = Date()
                }
            } else {
                details.append(ImportDetail(name: warehouse.name, kindName: "仓库",
                                            ok: false, reason: "仓库地址打不开"))
            }
        }
        store.persistWarehouses()
        if !details.isEmpty { lastDetails = details }
        message = "仓库刷新完成，源共 \(total) 个（已去重）"
    }
}
