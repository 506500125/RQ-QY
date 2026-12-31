import SwiftUI
import AVKit
#if os(iOS)
import UIKit
#endif

// 播放器：原生 AVPlayer 打底（画中画/AirPlay/系统解码），
// 上层加自己的控制层：倍速、清晰度、字幕/音轨、续播、手势（iPhone）。
struct PlayerScreen: View {
    let title: String
    let playInfo: PlayInfo
    var resumeSeconds: Double = 0
    var onProgress: ((Double, Double) -> Void)? = nil
    // 当前线路的地址全失败后，向外面要下一条线路；返回 nil 表示没有更多线路了。
    // 不传则只试 playInfo.urls 里的地址（现有调用不用改）。
    var fallbackProvider: (() async -> (label: String, info: PlayInfo)?)? = nil

    @State private var player: AVPlayer?
    @State private var errorText: String = ""
    @State private var isPlaying = false
    @State private var current: Double = 0
    @State private var duration: Double = 0
    @State private var rate: Float = 1.0
    @State private var showControls = true
    @State private var hintText: String = ""
    @State private var timeObserver: Any?
    @State private var subtitleOptions: [AVMediaSelectionOption] = []
    @State private var audioOptions: [AVMediaSelectionOption] = []
    @State private var qualityLabel: String = "自动"
    @State private var peakBitRate: Double = 0
    // 自动换线路的状态
    @State private var currentInfo: PlayInfo?          // 当前线路的播放信息
    @State private var currentLineLabel: String = "线路1"
    @State private var urlIndex: Int = 0               // 当前线路试到第几个地址
    @State private var lineNumber: Int = 1             // 第几条线路（给没名字的线路编号）
    @State private var fallbackAttempts: Int = 0       // 已向 fallbackProvider 要了几条，防死循环
    @State private var hasStarted = false              // 防 onAppear 重复 start
    @State private var isSwitching = false             // 正在换线路，防失败通知重复触发
    @State private var attemptGeneration: Int = 0      // 每次起播/停止递增，旧回调靠它失效
    @State private var playedSecondsThisAttempt: Double = 0  // 这条地址已正常播放的秒数（墙钟）
    @State private var mediaAdvancedThisAttempt: Double = 0  // 这条地址进度实际推进了几秒
    @State private var lastObservedTime: Double?
    @State private var lastTickDate: Date?
    @State private var lastKnownPosition: Double = 0   // 换线路时要保留的续播位置
    @State private var lastFailureReason: String = "没有拿到播放地址"
    @State private var noticeText: String = ""         // 播久了中途断的提示（不自动消失）
    @State private var wasPausedBeforeStart = false    // 开播前用户暂停过，恢复后重新给 15 秒
    @State private var statusObservation: NSKeyValueObservation?
    @State private var failedObserver: NSObjectProtocol?
    @State private var timeoutTask: Task<Void, Never>?
    @FocusState private var retryFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !errorText.isEmpty {
                // 全部线路都失败：中文错误 + 重试（tvOS 遥控器可聚焦选中）
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(errorText).multilineTextAlignment(.center)
                    Button("重试") { retryAll() }
                        .buttonStyle(.borderedProminent)
                        .focused($retryFocused)
                }
                .foregroundColor(.white).padding()
                .onAppear { retryFocused = true }
            } else if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
                    .overlay { gestureLayer }
                    .overlay(alignment: .top) { topBar }
                    .overlay(alignment: .bottom) { bottomBar }
                    .overlay { centerHint }
            } else {
                ProgressView().tint(.white)
            }
        }
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        #endif
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .onAppear { start() }
        .onDisappear { stop() }
    }

    // MARK: 控制层

    private var topBar: some View {
        HStack(spacing: 14) {
            Spacer()
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { r in
                    Button("\(r == 1.0 ? "正常" : String(format: "%.2gx", r))") { setRate(Float(r)) }
                }
            } label: {
                Label(rate == 1 ? "倍速" : String(format: "%.2gx", Double(rate)), systemImage: "speedometer")
            }
            Menu {
                Button("自动") { setQuality(0, label: "自动") }
                Button("高清优先") { setQuality(8_000_000, label: "高清") }
                Button("流畅优先") { setQuality(1_500_000, label: "流畅") }
                Button("省流量") { setQuality(600_000, label: "省流量") }
            } label: {
                Label(qualityLabel, systemImage: "rectangle.stack")
            }
            if !subtitleOptions.isEmpty || !audioOptions.isEmpty {
                Menu {
                    if !subtitleOptions.isEmpty {
                        Section("字幕") {
                            Button("关闭字幕") { select(option: nil, characteristic: .legible) }
                            ForEach(subtitleOptions, id: \.self) { opt in
                                Button(opt.displayName) { select(option: opt, characteristic: .legible) }
                            }
                        }
                    }
                    if !audioOptions.isEmpty {
                        Section("音轨") {
                            ForEach(audioOptions, id: \.self) { opt in
                                Button(opt.displayName) { select(option: opt, characteristic: .audible) }
                            }
                        }
                    }
                } label: {
                    Label("字幕/音轨", systemImage: "captions.bubble")
                }
            }
            #if os(iOS)
            if AVPictureInPictureController.isPictureInPictureSupported() {
                Button {
                    startPiP()
                } label: {
                    Label("画中画", systemImage: "pip.enter")
                }
            }
            #endif
        }
        .font(.subheadline)
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(LinearGradient(colors: [.black.opacity(0.55), .clear],
                                   startPoint: .top, endPoint: .bottom))
        .opacity(showControls ? 1 : 0)
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                }
                Button("-15秒") { seek(by: -15) }
                Button("+15秒") { seek(by: 15) }
                Text("\(timeText(current)) / \(timeText(duration))")
                    .font(.caption).monospacedDigit()
                Spacer()
            }
            if duration > 0 {
                #if os(iOS)
                Slider(value: Binding(get: { current }, set: { seek(to: $0) }),
                       in: 0...max(duration, 1))
                #else
                ProgressView(value: current, total: max(duration, 1))
                #endif
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.55)],
                                   startPoint: .top, endPoint: .bottom))
        .opacity(showControls ? 1 : 0)
    }

    private var centerHint: some View {
        VStack(spacing: 8) {
            if !hintText.isEmpty {
                Text(hintText)
                    .font(.headline).foregroundColor(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Capsule().fill(.black.opacity(0.55)))
            }
            if isSwitching {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("正在换下一条线路…")
                }
                .font(.subheadline).foregroundColor(.white)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Capsule().fill(.black.opacity(0.55)))
            }
            if !noticeText.isEmpty {
                Text(noticeText)
                    .font(.headline).foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.65)))
                    .padding(.horizontal, 24)
            }
        }
    }

    // iPhone 手势：单击显隐控制层、双击左右快退/快进、长按 2 倍速、横滑调进度
    private var gestureLayer: some View {
        #if os(iOS)
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { location in
                    if location.x < geo.size.width / 2 {
                        seek(by: -15); flash("快退 15 秒")
                    } else {
                        seek(by: 15); flash("快进 15 秒")
                    }
                }
                .onTapGesture(count: 1) {
                    withAnimation { showControls.toggle() }
                }
                .onLongPressGesture(minimumDuration: 0.4, pressing: { pressing in
                    if pressing {
                        player?.rate = 2.0
                        hintText = "2 倍速播放中"
                    } else {
                        player?.rate = isPlaying ? rate : 0
                        hintText = ""
                    }
                }, perform: {})
                .gesture(
                    DragGesture(minimumDistance: 40)
                        .onEnded { v in
                            guard duration > 0 else { return }
                            let delta = Double(v.translation.width / geo.size.width) * min(duration, 600)
                            if abs(delta) > 5 {
                                seek(by: delta)
                                flash(delta > 0 ? "快进 \(Int(delta)) 秒" : "快退 \(Int(-delta)) 秒")
                            }
                        }
                )
        }
        #else
        Color.clear
        #endif
    }

    // MARK: 播放控制

    private func start() {
        guard !hasStarted else { return }
        hasStarted = true
        currentInfo = playInfo
        currentLineLabel = "线路1"
        urlIndex = 0
        lineNumber = 1
        lastKnownPosition = resumeSeconds
        Task { @MainActor in
            await loadCurrentOrAdvance(resumeAt: resumeSeconds)
        }
    }

    // 依次试当前线路的地址；地址用完（或地址本身不对/格式播不了）再向
    // fallbackProvider 要下一条线路；全都没有了才报最终错误。
    @MainActor
    private func loadCurrentOrAdvance(resumeAt: Double) async {
        while true {
            guard let info = currentInfo else { showFinalError(); return }
            if urlIndex >= info.urls.count {
                // 最多向外面要 10 条线路，防止 provider 一直返回空地址死循环
                guard let fallbackProvider, fallbackAttempts < 10 else {
                    showFinalError(); return
                }
                let generationAtFetch = attemptGeneration
                let next = await fallbackProvider()
                // 等待期间用户已退出（stop 会递增 generation），不要再起播
                guard generationAtFetch == attemptGeneration else { return }
                guard let next else { showFinalError(); return }
                fallbackAttempts += 1
                lineNumber += 1
                currentInfo = next.info
                currentLineLabel = next.label.isEmpty ? "线路\(lineNumber)" : next.label
                urlIndex = 0
                continue
            }
            let urlString = info.urls[urlIndex]
            guard let url = URL(string: urlString) else {
                lastFailureReason = "播放地址不对"
                urlIndex += 1
                if urlIndex < info.urls.count || fallbackProvider != nil {
                    flash("\(currentLineLabel)不行，自动换下一条", duration: 2.5)
                }
                continue
            }
            guard playableFormat(urlString) else {
                lastFailureReason = "这个视频是 \(formatName(urlString)) 格式，苹果播放器播不了（只认 m3u8 / mp4）"
                urlIndex += 1
                if urlIndex < info.urls.count || fallbackProvider != nil {
                    flash("\(currentLineLabel)不行，自动换下一条", duration: 2.5)
                }
                continue
            }
            setupPlayer(url: url, headers: info.headers, resumeAt: resumeAt)
            return
        }
    }

    // 用一个地址真正起播：清理上一条的观察者，保留续播位置/倍速/清晰度。
    @MainActor
    private func setupPlayer(url: URL, headers: [String: String], resumeAt: Double) {
        teardownObservers()
        player?.pause()
        attemptGeneration += 1
        let generation = attemptGeneration
        playedSecondsThisAttempt = 0
        mediaAdvancedThisAttempt = 0
        wasPausedBeforeStart = false
        lastObservedTime = nil
        lastTickDate = nil
        noticeText = ""
        errorText = ""
        isSwitching = false
        subtitleOptions = []
        audioOptions = []
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        item.preferredPeakBitRate = peakBitRate
        let p = AVPlayer(playerItem: item)
        p.allowsExternalPlayback = true // AirPlay
        player = p
        if resumeAt > 1 {
            p.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
            lastKnownPosition = resumeAt
            // 只有第一次起播才提示续播，换线路时别盖掉「自动换下一条」的提示
            if resumeAt > 10 && lineNumber == 1 && urlIndex == 0 && fallbackAttempts == 0 {
                flash("已续播到 \(timeText(resumeAt))")
            }
        }
        p.play()
        if rate != 1 { p.rate = rate } // play() 会把倍速重置成 1，恢复用户选的倍速
        isPlaying = true
        timeObserver = p.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { t in
            guard generation == attemptGeneration else { return }
            let now = Date()
            current = t.seconds.isFinite ? t.seconds : 0
            if let d = p.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
            isPlaying = p.rate > 0
            if let last = lastObservedTime {
                let delta = current - last
                // 只算正常推进，拖进度的大跳不算（快进 15 秒等）
                if delta > 0 && delta < 5 { mediaAdvancedThisAttempt += delta }
            }
            lastObservedTime = current
            if p.timeControlStatus == .playing, let lastTick = lastTickDate {
                let wall = now.timeIntervalSince(lastTick)
                if wall > 0 && wall < 3 { playedSecondsThisAttempt += wall }
            }
            lastTickDate = now
            lastKnownPosition = current
            // 中途断过又自己恢复播放了，撤掉提示
            if p.timeControlStatus == .playing && !noticeText.isEmpty { noticeText = "" }
            onProgress?(current, duration)
        }
        // 失败判定一：item 状态变 failed
        statusObservation = item.observe(\.status, options: [.new]) { observedItem, _ in
            guard observedItem.status == .failed else { return }
            let reason = observedItem.error.map {
                "播放失败（系统提示：\($0.localizedDescription)）"
            } ?? "播放失败"
            Task { @MainActor in
                handleFailure(reason: reason, generation: generation)
            }
        }
        // 失败判定二：播到一半断了
        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { _ in
            Task { @MainActor in
                handleFailure(reason: "播放到一半断了", generation: generation)
            }
        }
        // 失败判定三：开播 15 秒还没真正开始播
        scheduleTimeoutCheck(generation: generation)
        Task {
            if let group = try? await asset.loadMediaSelectionGroup(for: .legible),
               generation == attemptGeneration {
                subtitleOptions = group.options
            }
            if let group = try? await asset.loadMediaSelectionGroup(for: .audible),
               generation == attemptGeneration {
                audioOptions = group.options
            }
        }
    }

    @MainActor
    private func scheduleTimeoutCheck(generation: Int) {
        timeoutTask?.cancel()
        timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { checkStartTimeout(generation: generation) }
        }
    }

    @MainActor
    private func checkStartTimeout(generation: Int) {
        guard generation == attemptGeneration, !isSwitching,
              errorText.isEmpty, let player else { return }
        // 进度已经推进过，说明开始播了，超时判定不再适用
        guard mediaAdvancedThisAttempt < 0.5 else { return }
        // 兜底：失败发生在 KVO 装上之前时 item 已是 failed，别误判成用户暂停
        if player.currentItem?.status == .failed {
            handleFailure(reason: "播放失败", generation: generation)
            return
        }
        switch player.timeControlStatus {
        case .waitingToPlayAtSpecifiedRate:
            if wasPausedBeforeStart {
                // 刚从用户暂停恢复，缓冲还没来得及，重新给满 15 秒
                wasPausedBeforeStart = false
                scheduleTimeoutCheck(generation: generation)
            } else {
                handleFailure(reason: "这条线路 15 秒还没开始播放，太慢或被拦了",
                              generation: generation)
            }
        case .paused:
            // 用户自己暂停了不算失败，等他再播放后重新计时
            wasPausedBeforeStart = true
            scheduleTimeoutCheck(generation: generation)
        case .playing:
            // 状态在播但进度没推进，再等一轮看
            scheduleTimeoutCheck(generation: generation)
        @unknown default:
            scheduleTimeoutCheck(generation: generation)
        }
    }

    @MainActor
    private func handleFailure(reason: String, generation: Int) {
        guard generation == attemptGeneration, !isSwitching,
              errorText.isEmpty, player != nil else { return }
        if !reason.isEmpty { lastFailureReason = reason }
        if playedSecondsThisAttempt > 30 {
            // 已经正常播了挺久，中途断了不自动跳线路，只提示
            guard noticeText.isEmpty else { return }
            noticeText = "播放中断了。这条线路已经播了挺久，就不自动换了，退出来重新进一次试试。"
            showControls = true
            player?.pause()
            isPlaying = false
            timeoutTask?.cancel()
            timeoutTask = nil
            return
        }
        isSwitching = true
        let position = lastKnownPosition
        flash("\(currentLineLabel)不行，自动换下一条", duration: 2.5)
        urlIndex += 1
        Task { @MainActor in
            await loadCurrentOrAdvance(resumeAt: position)
        }
    }

    private func showFinalError() {
        attemptGeneration += 1 // 让已排队的旧失败回调失效
        teardownObservers()
        player?.pause()
        player = nil
        isPlaying = false
        isSwitching = false
        noticeText = ""
        hintText = ""
        errorText = "播不了，能试的线路都试过了。\n原因：\(lastFailureReason)\n点「重试」再试一次，或者退出来换个源。"
    }

    // 全部失败后点「重试」：从第一条线路重新试，位置保留失败前的位置。
    // 注意 fallbackProvider 若是外部维护的迭代器，重试时它可能已耗尽，
    // 那就只会重试图 playInfo 的地址——需要父级在重试时重置 provider 状态。
    private func retryAll() {
        errorText = ""
        noticeText = ""
        hintText = ""
        isSwitching = false
        currentInfo = playInfo
        currentLineLabel = "线路1"
        urlIndex = 0
        lineNumber = 1
        fallbackAttempts = 0
        let position = lastKnownPosition > 0 ? lastKnownPosition : resumeSeconds
        Task { @MainActor in
            await loadCurrentOrAdvance(resumeAt: position)
        }
    }

    private func teardownObservers() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
        }
        failedObserver = nil
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    private func stop() {
        attemptGeneration += 1 // 让旧回调和等待中的换线路失效
        teardownObservers()
        isSwitching = false
        onProgress?(current, duration)
        player?.pause()
    }

    private func togglePlay() {
        guard let player else { return }
        if player.rate > 0 {
            player.pause(); isPlaying = false
        } else {
            player.rate = rate; isPlaying = true
        }
    }

    private func seek(by delta: Double) { seek(to: current + delta) }

    private func seek(to seconds: Double) {
        let target = max(0, min(seconds, duration > 0 ? duration : seconds))
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
        current = target
        lastKnownPosition = target
        lastObservedTime = target // 拖进度不算「正常推进」
    }

    private func setRate(_ r: Float) {
        rate = r
        if isPlaying { player?.rate = r }
        flash(r == 1 ? "正常速度" : String(format: "%.2g 倍速", Double(r)))
    }

    private func setQuality(_ newPeakBitRate: Double, label: String) {
        peakBitRate = newPeakBitRate // 换线路时带到新 item 上
        player?.currentItem?.preferredPeakBitRate = newPeakBitRate
        qualityLabel = label
        flash("清晰度：\(label)（m3u8 多档时生效）")
    }

    private func select(option: AVMediaSelectionOption?, characteristic: AVMediaCharacteristic) {
        guard let item = player?.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: characteristic)
        else { return }
        item.select(option, in: group)
    }

    #if os(iOS)
    private func startPiP() {
        // VideoPlayer 内部的画中画由系统控制层提供；这里触发后台播放会话，
        // 用户也可点系统画中画按钮。保留入口按钮方便发现。
        flash("点播放器右上角画中画按钮，或切到后台自动小窗")
    }
    #endif

    private func flash(_ text: String, duration: Double = 1.6) {
        hintText = text
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            if hintText == text { hintText = "" }
        }
    }

    private func timeText(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "00:00" }
        let t = Int(s)
        if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) }
        return String(format: "%02d:%02d", t / 60, t % 60)
    }
}
