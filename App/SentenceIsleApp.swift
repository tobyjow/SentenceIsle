import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

@main
struct SentenceIsleApp: App {
    var body: some Scene {
        WindowGroup { TodayView() }
    }
}

enum PracticeOrder {
    static func weave(_ groups: [LessonScene]) -> [Sentence] {
        let buckets = Dictionary(grouping: groups) { $0.cards.first?.level ?? "" }
        return StudySelection.levels.flatMap { level -> [Sentence] in
            let groups = buckets[level] ?? []
            let count = groups.map { $0.cards.count }.max() ?? 0
            return (0..<count).flatMap { index in
                groups.compactMap { index < $0.cards.count ? $0.cards[index] : nil }
            }
        }
    }
}

struct ProgressBackup: Codable {
    let version: Int
    let events: [ReviewEvent]

    static let byteLimit = 32 * 1024 * 1024

    static func decode(_ data: Data) throws -> ProgressBackup {
        guard data.count <= byteLimit else { throw StoreError.invalidRecord }
        let backup = try JSONDecoder().decode(Self.self, from: data)
        guard backup.version == 1, backup.events.allSatisfy(\.isValid) else { throw StoreError.invalidRecord }
        return backup
    }
}

extension ProgressBackup: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw StoreError.invalidRecord }
        self = try Self.decode(data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.byteLimit else { throw StoreError.invalidRecord }
        return FileWrapper(regularFileWithContents: data)
    }
}

struct PlaybackClaim<Player: AnyObject> {
    private var active: Player?

    mutating func register(_ player: Player) {
        active = player
    }

    mutating func take(matching completion: Player? = nil) -> Player? {
        guard let active, completion == nil || active === completion else { return nil }
        self.active = nil
        return active
    }
}

@MainActor
final class StudyModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var catalogueCount: Int?
    @Published private var queue = StudyQueues()
    @Published private(set) var nextRefresh: Date?
    var new: [Sentence] { queue.new }
    var due: [Sentence] { queue.due }
    var todayReviewed: [Sentence] { queue.todayReviewed }
    var learnedToday: Int { queue.learnedToday }
    var total: Int { queue.totalLearned }
    var eligibleNew: Int { queue.eligibleNew }
    @Published var error: String?
    @Published var cloudStatus: String?
    @Published var syncing = false
    let cloud = CloudReviews.configured
    private var store: ReviewStore?
    private var projection: StudyProjection?
    private var startup: Task<Void, Never>?
    private var catalogue: StudyCatalogue?
    @Published private(set) var playingSentenceID: String?
    private var playback = PlaybackClaim<AVAudioPlayer>()
    private var dailyGoal = StudySchedule.defaultDailyGoal
    private var selection = StudySelection()

    func reload(dailyGoal: Int? = nil, selection: StudySelection? = nil) {
        if let dailyGoal { self.dailyGoal = dailyGoal }
        if let selection { self.selection = selection }
        let now = Date.now, calendar = Calendar.current
        guard let catalogue, let snapshot = projection?.cachedQueues(catalogue: catalogue, now: now,
                      dailyGoal: self.dailyGoal, calendar: calendar, selection: self.selection) else {
            startIfNeeded()
            return
        }
        if !snapshot.reused { queue = snapshot.value }
        let refresh = [calendar.dateInterval(of: .day, for: now)?.end, snapshot.value.nextDue]
            .compactMap { $0 }.min()
        if nextRefresh != refresh { nextRefresh = refresh }
        if error != nil { error = nil }
    }

    func moreNew(limit: Int? = nil) -> [Sentence] {
        guard let catalogue else { return [] }
        return projection?.moreNew(catalogue: catalogue, selection: selection, limit: limit ?? dailyGoal) ?? []
    }

    private func startIfNeeded() {
        guard startup == nil else { return }
        startup = Task {
            defer { startup = nil }
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let deck = try Deck.bundled()
                    let store = try ReviewStore.local()
                    return (store, try StudyProjection(events: store.all()), StudyCatalogue(PracticeOrder.weave(deck.groups)))
                }.value
                (store, projection, catalogue) = prepared
                catalogueCount = prepared.2.cards.count
                reload()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func rate(_ card: Sentence, _ rating: RecallRating) -> Bool {
        do {
            guard let store else { return false }
            let inserted = try store.merge([ReviewEvent(sentenceID: card.id, at: .now, rating: rating)])
            refreshAfterCommit(inserted)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func refreshAfterCommit(_ inserted: [ReviewEvent]) {
        do {
            try projection?.apply(inserted)
        } catch {
            projection = nil
        }
        reload()
    }

    func makeBackup() throws -> ProgressBackup {
        guard let store else { throw StoreError.invalidRecord }
        return ProgressBackup(version: 1, events: try store.all())
    }

    func restoreBackup(_ data: Data) throws -> Int {
        guard let store else { throw StoreError.invalidRecord }
        let inserted = try store.merge(ProgressBackup.decode(data).events)
        refreshAfterCommit(inserted)
        return inserted.count
    }

    func stopAudio() { _ = stopAudio(matching: nil) }

    private func stopAudio(matching completion: AVAudioPlayer?) -> Bool {
        guard let player = playback.take(matching: completion) else { return false }
        player.stop()
        playingSentenceID = nil
        return true
    }

    func toggleAudio(_ card: Sentence) {
        let wasPlaying = playingSentenceID == card.id
        stopAudio()
        guard !wasPlaying else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            let next = try AVAudioPlayer(contentsOf: card.media("mp3"))
            next.delegate = self
            guard next.play() else {
                error = "暂时无法播放这句朗读。"
                return
            }
            playback.register(next)
            playingSentenceID = card.id
        } catch {
            self.error = "暂时无法播放这句朗读。"
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finishAudio(player, failed: !flag)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        finishAudio(player, failed: true)
    }

    private nonisolated func finishAudio(_ completed: AVAudioPlayer, failed: Bool) {
        Task { @MainActor [weak self] in
            guard let self, stopAudio(matching: completed) else { return }
            if failed { error = "暂时无法播放这句朗读。" }
        }
    }

    func sync() async {
        await startup?.value
        guard let cloud, let store, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let incoming = try await cloud.exchange(local: store.all())
            let inserted = try store.merge(incoming)
            refreshAfterCommit(inserted)
            cloudStatus = "已同步。"
        } catch {
            cloudStatus = error.localizedDescription
        }
    }
}

enum SessionMode: CaseIterable, Equatable, Hashable {
    case study, review, revisit
}

struct SessionRun: Identifiable, Hashable {
    let id = UUID()
    let cards: [Sentence]
    let mode: SessionMode
    let listenFirst: Bool
    let startIndex: Int

    init(cards: [Sentence], mode: SessionMode, listenFirst: Bool, startIndex: Int = 0) {
        self.cards = cards
        self.mode = mode
        self.listenFirst = listenFirst
        self.startIndex = startIndex
    }

    // The navigation destination is the run, not its potentially large card payload.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private enum IsleColor {
    static let canvas = token(0xF5F0E8)
    static let ink = token(0x26243A)
    static let muted = token(0x655C51)
    static let edge = token(0xE8DFD0)
    static let action = token(0x354C91)
    static let accent = token(0x314889)

    private static func token(_ rgb: Int) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}

enum ReadingPageSelection {
    static func reconcile(_ selected: String?, from previous: [String], to available: [String]) -> String? {
        guard !available.isEmpty else { return nil }
        if let selected, available.contains(selected) { return selected }
        let position = selected.flatMap { previous.firstIndex(of: $0) } ?? 0
        return available[min(position, available.count - 1)]
    }

    static func adjacent(to selected: String, in pages: [String], forward: Bool) -> String? {
        guard let current = pages.firstIndex(of: selected) else { return nil }
        let position = current + (forward ? 1 : -1)
        return pages.indices.contains(position) ? pages[position] : nil
    }
}

private struct TodayView: View {
    @StateObject private var model = StudyModel()
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("cloud.syncEnabled") private var cloudEnabled = false
    @AppStorage(Self.settingsKey("dailyGoal")) private var dailyGoal = StudySchedule.defaultDailyGoal
    @AppStorage(Self.settingsKey("topic")) private var topic = ""
    @AppStorage(Self.settingsKey("level")) private var level = ""
    @AppStorage(Self.settingsKey("listenFirst")) private var listenFirst = false
    private struct Note: Identifiable {
        let card: Sentence
        let mode: SessionMode
        var id: String { card.id }
    }

    @State private var session: SessionRun?
    @State private var noteID: String?
    @State private var showSettings = false
    @State private var showBackupExport = false
    @State private var showBackupImport = false
    @State private var backupDocument: ProgressBackup?
    @State private var backupStatus: String?
    private static func settingsKey(_ name: String) -> String {
        let key = "study." + name
        return ProcessInfo.processInfo.environment["SENTENCE_ISLE_TEST_DATABASE"].map { key + "." + $0 } ?? key
    }
    private var selection: StudySelection { .init(topic: topic, level: level) }
    private var scopeName: String {
        let labels = [Sentence.topicLabels[topic], level.isEmpty ? nil : level].compactMap { $0 }
        return labels.isEmpty ? "全部主题与难度" : labels.joined(separator: " · ")
    }
    private var idleDeadline: Date? { phase == .active && session == nil ? model.nextRefresh : nil }

    private var homeNotes: [Note] {
        let active = model.due.prefix(1).map { Note(card: $0, mode: .review) }
            + model.new.prefix(5).map { Note(card: $0, mode: .study) }
        return active.isEmpty ? model.todayReviewed.map { Note(card: $0, mode: .revisit) } : active
    }

    var body: some View {
        let notes = homeNotes
        let ids = notes.map(\.id)
        let activeID = ReadingPageSelection.reconcile(noteID, from: ids, to: ids)
        let activeNote = notes.first { $0.id == activeID }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let error = model.error {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error).foregroundStyle(.red)
                            Button("重试") { model.reload() }
                        }
                        .padding(24)
                    } else if model.catalogueCount == nil {
                        ProgressView("正在载入学习进度")
                            .padding(24)
                    }
                    if model.catalogueCount != nil {
                        if notes.isEmpty {
                            quietHome
                        } else {
                            noteShelf(notes, ids: ids, active: activeID)
                        }
                    }
                }
                .frame(maxWidth: ReadingLayout.pageWidth)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 28)
            }
            .background(IsleColor.canvas.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.catalogueCount != nil, let activeNote {
                    homeFooter(activeNote, ids: ids)
                }
            }
            .navigationTitle("句屿")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(IsleColor.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("设置", systemImage: "gearshape") { showSettings = true }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("open-settings")
                }
            }
            .navigationDestination(item: $session) { run in
                StudyScreen(run: run, model: model) {
                    session = nil
                    if cloudEnabled { Task { await model.sync() } }
                }
            }
            .sheet(isPresented: $showSettings) { settings }
        }
        .tint(IsleColor.accent)
        .task { model.reload(dailyGoal: dailyGoal, selection: selection); if cloudEnabled { await model.sync() } }
        .onChange(of: notes.map(\.id), initial: true) { previous, available in
            noteID = ReadingPageSelection.reconcile(noteID, from: previous, to: available)
        }
        .onChange(of: noteID) { _, _ in
            if session == nil { model.stopAudio() }
        }
        .onChange(of: showSettings) { _, shown in if shown { model.stopAudio() } }
        .onChange(of: dailyGoal) { _, value in model.reload(dailyGoal: value) }
        .onChange(of: topic) { _, _ in model.reload(selection: selection) }
        .onChange(of: level) { _, _ in model.reload(selection: selection) }
        .onChange(of: phase) { _, next in
            if next == .active {
                model.reload()
                if cloudEnabled { Task { await model.sync() } }
            } else {
                model.stopAudio()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            if phase == .active { model.reload() }
        }
        .task(id: idleDeadline) {
            guard let idleDeadline else { return }
            do {
                try await Task.sleep(for: .seconds(max(0.01, idleDeadline.timeIntervalSinceNow)))
                model.reload()
            } catch {}
        }
    }

    private func homeFooter(_ note: Note, ids: [String]) -> some View {
        VStack(spacing: 1) {
            switch note.mode {
            case .revisit:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { reviewedActions(note) }
                    VStack(spacing: 2) { reviewedActions(note) }
                }
            case .review, .study:
                openButton(note)
            }
            if ids.count > 1 {
                HStack(spacing: 10) {
                    pageArrow(forward: false, target: ReadingPageSelection.adjacent(to: note.id, in: ids, forward: false))
                    swipeHint
                    pageArrow(forward: true, target: ReadingPageSelection.adjacent(to: note.id, in: ids, forward: true))
                }
            }
        }
        .padding(.horizontal, ReadingLayout.inset)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(IsleColor.canvas)
    }

    @ViewBuilder private func reviewedActions(_ note: Note) -> some View {
        Button("查看详情") { open(note) }
            .buttonStyle(InkButtonStyle(quiet: true, minimumWidth: 104))
            .accessibilityIdentifier("revisit-today")
        if model.eligibleNew > 0 {
            Button("学习更多") { studyMore() }
                .buttonStyle(InkButtonStyle(minimumWidth: 104))
                .accessibilityIdentifier("study-more")
        } else {
            Button("换个范围") { showSettings = true }
                .buttonStyle(InkButtonStyle(minimumWidth: 104))
                .accessibilityIdentifier("change-scope")
        }
    }

    private var swipeHint: some View {
        Text("左右滑动换一句")
            .font(.footnote)
            .foregroundStyle(IsleColor.muted)
            .multilineTextAlignment(.center)
            .accessibilityLabel("可横向滚动浏览其他句子")
            .accessibilityIdentifier("note-swipe-hint")
    }

    private func pageArrow(forward: Bool, target: String?) -> some View {
        let title = forward ? "下一句" : "上一句"
        return Button {
            if let target { moveNote(to: target) }
        } label: {
            Image(systemName: forward ? "chevron.forward" : "chevron.backward")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(IsleColor.accent)
        .opacity(target == nil ? 0.38 : 1)
        .disabled(target == nil)
        .accessibilityLabel(title)
        .accessibilityIdentifier(forward ? "note-next" : "note-previous")
    }

    private func moveNote(to id: String) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { noteID = id }
    }

    private func noteShelf(_ notes: [Note], ids: [String], active: String?) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(notes) { note in
                    let current = active == note.id
                    notePage(note, isCurrent: current)
                        .containerRelativeFrame(.horizontal)
                        .accessibilityHidden(!current)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $noteID)
        .accessibilityIdentifier("note-shelf")
        .accessibilityScrollAction { edge in
            guard let active, edge == .leading || edge == .trailing,
                  let next = ReadingPageSelection.adjacent(to: active, in: ids, forward: edge == .trailing) else { return }
            moveNote(to: next)
        }
    }

    private func notePage(_ note: Note, isCurrent: Bool) -> some View {
        let isReview = note.mode == .review
        let label: String = switch note.mode {
        case .review: "旧句重逢"
        case .study: note.card.topicLabel ?? "随手一句"
        case .revisit: "今日已读 · \(note.card.topicLabel ?? "随手一句")"
        }
        return ReadingPage(card: note.card) {
            Text(label)
                .font(.footnote.weight(.semibold)).foregroundStyle(IsleColor.muted)
            ReadingHeading(text: isReview ? "再想想这句怎么说。" : note.card.en, isPrompt: isReview)
                .accessibilityIdentifier(isCurrent ? "current-note-copy" : "note-copy-\(note.id)")
            if !isReview {
                SentenceAudioButton(model: model, card: note.card, usesInk: true)
                    .accessibilityIdentifier(isCurrent ? "play-home-sentence" : "note-play-\(note.id)")
            }
        }
    }

    private func openButton(_ note: Note) -> some View {
        let isReview = note.mode == .review
        return Button(isReview ? "重温这一句" : "查看详情") {
            open(note)
        }
        .buttonStyle(InkButtonStyle(minimumWidth: 104))
        .accessibilityHint("打开这一句的练习")
        .accessibilityIdentifier(isReview ? "begin-review" : "begin-study")
    }

    private func open(_ note: Note) {
        model.stopAudio()
        switch note.mode {
        case .review:
            let remaining = model.due.filter { $0.id != note.id }
            session = SessionRun(cards: [note.card] + remaining, mode: .review, listenFirst: listenFirst)
        case .study:
            let remaining = model.new.filter { $0.id != note.id }
            session = SessionRun(cards: [note.card] + remaining, mode: .study, listenFirst: listenFirst)
        case .revisit:
            let cards = model.todayReviewed
            let start = cards.firstIndex { $0.id == note.id } ?? 0
            session = SessionRun(cards: cards, mode: .revisit, listenFirst: listenFirst, startIndex: start)
        }
    }

    private func studyMore() {
        model.stopAudio()
        let cards = model.moreNew()
        if !cards.isEmpty {
            session = SessionRun(cards: cards, mode: .study, listenFirst: listenFirst)
        }
    }

    private var quietHome: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(model.eligibleNew == 0 ? "换个场景看看" : "今天读到这里",
                  systemImage: model.eligibleNew == 0 ? "map" : "cup.and.saucer")
                .font(.title3.weight(.medium)).foregroundStyle(IsleColor.ink)
            Text(model.eligibleNew == 0 ? "这个范围没有新句，可以试试别的主题或难度。" : "读过的句子都记下了，下次见。")
                .font(.subheadline).foregroundStyle(IsleColor.muted)
            if model.eligibleNew == 0 {
                Button("打开设置") { showSettings = true }
                    .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }

    private var goalControl: some View {
        let row = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return row {
            Text("每日新句")
                .frame(maxWidth: .infinity, alignment: .leading)
            goalButtons
        }
    }

    private var goalButtons: some View {
        HStack {
            Button { dailyGoal -= 1 } label: { Image(systemName: "minus.circle.fill").frame(width: 44, height: 44) }
                .accessibilityLabel("减少一句")
                .accessibilityIdentifier("goal-minus")
                .disabled(dailyGoal <= StudySchedule.dailyGoalRange.lowerBound)
            Text("\(dailyGoal) 句")
                .monospacedDigit()
                .accessibilityIdentifier("goal-value")
            Button { dailyGoal += 1 } label: { Image(systemName: "plus.circle.fill").frame(width: 44, height: 44) }
                .accessibilityLabel("增加一句")
                .accessibilityIdentifier("goal-plus")
                .disabled(dailyGoal >= StudySchedule.dailyGoalRange.upperBound)
        }
        .buttonStyle(.borderless)
    }

    private var goalSettings: some View {
        Form {
            Section("阅读记录") {
                LabeledContent("已学句子") { Text("\(model.total)").accessibilityIdentifier("learned-count") }
                LabeledContent("到期复习", value: "\(model.due.count)")
                LabeledContent("今天读过", value: "\(model.learnedToday) 句")
            }
            Section {
                goalControl
            } footer: {
                Text("每天可学 1–20 句。调整只影响新句，不改变已有进度或到期复习。")
            }
        }
        .readingSettingsPage("学习记录")
    }

    private var scopeSettings: some View {
        Form {
            Section {
                Picker("主题", selection: $topic) {
                    Text("全部主题").tag("")
                    ForEach(Sentence.topicLabels.keys.sorted(), id: \.self) { key in
                        Text(Sentence.topicLabels[key] ?? key).tag(key)
                    }
                }
                .accessibilityIdentifier("scope-topic")
                Picker("难度", selection: $level) {
                    Text("全部难度").tag("")
                    ForEach(StudySelection.levels, id: \.self) { value in
                        Text(value).tag(value)
                    }
                }
                .accessibilityIdentifier("scope-level")
                if !topic.isEmpty || !level.isEmpty {
                    Button("清除筛选") { topic = ""; level = "" }
                }
            } footer: {
                Text("仅筛选新句。切换主题或难度不会重置每日配额，也不会隐藏到期复习。")
            }
        }
        .readingSettingsPage("新句范围")
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("阅读") {
                    NavigationLink { scopeSettings } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("新句范围")
                            Text(scopeName).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("open-scope")
                    NavigationLink("学习记录") { goalSettings }
                        .accessibilityIdentifier("open-goal")
                }
                Section("复习方式") {
                    Toggle("先听整句，再看答案", isOn: $listenFirst)
                }
                Section("学习进度") {
                    Button("导出进度备份") {
                        do {
                            backupDocument = try model.makeBackup()
                            showBackupExport = true
                        } catch {
                            backupStatus = "无法导出学习进度。"
                        }
                    }
                    .accessibilityIdentifier("export-progress")
                    Button("从备份合并进度") { showBackupImport = true }
                        .accessibilityIdentifier("import-progress")
                    if let backupStatus { Text(backupStatus).font(.footnote) }
                    if model.cloud != nil {
                        Toggle("iCloud 同步", isOn: $cloudEnabled)
                            .onChange(of: cloudEnabled) { _, enabled in
                                if enabled { Task { await model.sync() } }
                            }
                        if cloudEnabled {
                            Button(model.syncing ? "正在同步…" : "立即同步") { Task { await model.sync() } }
                                .disabled(model.syncing)
                        }
                        if let status = model.cloudStatus { Text(status).font(.footnote) }
                    } else {
                        Text("进度保存在这台设备上。学习与复习无需联网。")
                            .font(.subheadline)
                    }
                }
                Section("关于") {
                    Text("按主题和难度练习英语句子。词库来自 Word Atlas，不按考试分类。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let count = model.catalogueCount {
                        LabeledContent("词光句库", value: "\(count) 句")
                            .accessibilityIdentifier("deck-scope")
                    }
                    NavigationLink("隐私政策") { privacy }
                        .accessibilityIdentifier("open-privacy")
                }
                Section("素材来源") {
                    Link("Word Atlas contributors", destination: URL(string: "https://github.com/designfuchen/word-atlas")!)
                    Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    Link("Swift FSRS · MIT", destination: URL(string: "https://github.com/open-spaced-repetition/swift-fsrs")!)
                    Text("从词光选取原句、译文、插画及录音，重新编排为主题句卡。文字、插画及录音由原项目生成，非官方考试真题。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(IsleColor.canvas.ignoresSafeArea())
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showSettings = false }.accessibilityIdentifier("settings-done")
                }
            }
            .fileExporter(isPresented: $showBackupExport, document: backupDocument,
                          contentType: .json, defaultFilename: "句屿-进度备份") { result in
                switch result {
                case .success: backupStatus = "已保存进度备份。"
                case .failure: backupStatus = "未能保存进度备份。"
                }
            }
            .fileImporter(isPresented: $showBackupImport, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    guard let size, size <= ProgressBackup.byteLimit else { throw StoreError.invalidRecord }
                    let count = try model.restoreBackup(Data(contentsOf: url))
                    backupStatus = count == 0 ? "没有新进度需要合并。" : "已合并 \(count) 条复习记录。"
                } catch {
                    backupStatus = "无法合并这份备份，已有进度未被覆盖。"
                }
            }
        }
    }

    private var privacy: some View {
        Form {
            Section("本机学习") {
                Text("句子、插图及朗读可离线使用。每日目标、复习时间和评分保存在本机，用于安排下一次复习。应用不要求注册，不含广告、分析或跨应用跟踪。")
                    .accessibilityIdentifier("privacy-local")
            }
            if model.cloud != nil {
                Section("可选 iCloud 同步") {
                    Text("开启后，句卡编号、复习时间和评分同步到当前 Apple 账户的私有 iCloud 空间。关闭同步后，已同步的记录不会自动删除。每日目标不参与同步。")
                }
            }
            Section("管理数据") {
                Text("你可自行将进度备份导出到「文件」，或从备份合并。可通过系统设置删除应用及本机数据；删除应用不会自动删除系统备份或已同步的 iCloud 记录。")
            }
        }
        .readingSettingsPage("隐私政策")
    }
}

private extension View {
    func readingSettingsPage(_ title: String) -> some View {
        scrollContentBackground(.hidden)
            .background(IsleColor.canvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct StudyActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(12)
            .frame(minHeight: 44)
            .foregroundStyle(Color.white)
            .background(IsleColor.action, in: RoundedRectangle(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct InkButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 10
    var quiet = false
    var minimumWidth: CGFloat = 44

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(quiet ? .subheadline : .headline, design: .serif).weight(.semibold))
            .foregroundStyle(IsleColor.accent)
            .padding(.bottom, 7)
            .overlay(alignment: .bottom) {
                PenStroke()
                    .fill(IsleColor.accent.opacity(configuration.isPressed ? 1 : quiet ? 0.42 : 0.62))
                    .frame(height: 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minimumWidth, minHeight: 48)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.86 : 1)
    }
}

private struct PenStroke: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: 0, y: h * 0.76))
        path.addQuadCurve(to: CGPoint(x: w, y: h * 0.24),
                          control: CGPoint(x: w * 0.48, y: -h * 0.12))
        path.addQuadCurve(to: CGPoint(x: 0, y: h * 0.76),
                          control: CGPoint(x: w * 0.44, y: h * 1.08))
        path.closeSubpath()
        return path
    }
}

private enum ReadingLayout {
    static let pageWidth: CGFloat = 680
    static let textWidth: CGFloat = 600
    static let inset: CGFloat = 24
}

private struct ReadingPage<Content: View>: View {
    let card: Sentence
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            ReadingIllustration(card: card)
                .mask { ArtFeather() }
            VStack(alignment: .leading, spacing: 12, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, ReadingLayout.inset)
                .padding(.top, 9)
                .frame(maxWidth: ReadingLayout.textWidth)
        }
        .frame(maxWidth: ReadingLayout.pageWidth)
    }
}

private struct ArtFeather: View {
    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let height = max(1, proxy.size.height)
            // Keep the illustration opaque in the center; let the actual paper show at the edges.
            let side = min(0.17, 62 / width)
            let top = min(0.19, 62 / height)
            let bottom = min(0.31, 112 / height)
            feather(entrance: top, exit: bottom, from: .top, to: .bottom)
                .mask {
                    feather(entrance: side, exit: side, from: .leading, to: .trailing)
                }
        }
    }

    private func feather(entrance: CGFloat, exit: CGFloat, from: UnitPoint, to: UnitPoint) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .white.opacity(0.16), location: entrance * 0.24),
            .init(color: .white.opacity(0.57), location: entrance * 0.55),
            .init(color: .white.opacity(0.92), location: entrance * 0.82),
            .init(color: .white, location: entrance),
            .init(color: .white, location: 1 - exit),
            .init(color: .white.opacity(0.92), location: 1 - exit * 0.82),
            .init(color: .white.opacity(0.57), location: 1 - exit * 0.55),
            .init(color: .white.opacity(0.16), location: 1 - exit * 0.24),
            .init(color: .clear, location: 1)
        ], startPoint: from, endPoint: to)
    }
}

private struct ReadingHeading: View {
    let text: String
    var isPrompt = false

    var body: some View {
        Text(text)
            .font(.system(isPrompt ? .title2 : .largeTitle, design: isPrompt ? .default : .serif).weight(.medium))
            .foregroundStyle(IsleColor.ink)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

@MainActor
final class IllustrationCache {
    static let shared = IllustrationCache()
    private let images = NSCache<NSURL, UIImage>()

    init() {
        images.countLimit = 12
        images.totalCostLimit = 12 * 1_024 * 1_024
    }

    func image(at url: URL) -> UIImage? {
        let key = url as NSURL
        if let image = images.object(forKey: key) { return image }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1_048_576
        images.setObject(image, forKey: key, cost: cost)
        return image
    }
}

private struct ReadingIllustration: View {
    let card: Sentence

    var body: some View {
        GeometryReader { proxy in
            if let image = IllustrationCache.shared.image(at: card.media("webp")) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height,
                           alignment: card.key == "thursday" ? .bottom : .center)
                    .clipped()
            } else {
                Rectangle().fill(Color.accentColor.opacity(0.08))
                    .overlay(Image(systemName: "book").font(.largeTitle).foregroundStyle(Color.accentColor))
            }
        }
        .aspectRatio(1.28, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct SentenceAudioButton: View {
    @ObservedObject var model: StudyModel
    let card: Sentence
    var usesInk = false

    var body: some View {
        let playing = model.playingSentenceID == card.id
        let button = Button {
            model.toggleAudio(card)
        } label: {
            let label = Label(playing ? "停止朗读" : "发音",
                              systemImage: playing ? "stop.fill" : "speaker.wave.2")
            if usesInk {
                label
            } else {
                label
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(IsleColor.accent)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
        if usesInk {
            button.buttonStyle(InkButtonStyle(horizontalPadding: 0, quiet: true))
        } else {
            button.buttonStyle(.plain)
        }
    }
}

private struct StudyScreen: View {
    let run: SessionRun
    @ObservedObject var model: StudyModel
    let finish: () -> Void
    @State private var index: Int
    @State private var revealed = false
    @State private var showingTranslation = false

    init(run: SessionRun, model: StudyModel, finish: @escaping () -> Void) {
        self.run = run
        self.model = model
        self.finish = finish
        _index = State(initialValue: min(max(0, run.startIndex), max(0, run.cards.count - 1)))
    }

    private var isReview: Bool { run.mode == .review }
    private var cue: ReviewCue { isReview && run.listenFirst ? .audio : .chinese }
    private var title: String {
        switch run.mode {
        case .review: "到期复习"
        case .study: "今日新句"
        case .revisit: "今日已读"
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("reading-top")
                        .accessibilityHidden(true)
                    if let error = model.error {
                        Text(error).foregroundStyle(.red)
                            .padding(ReadingLayout.inset)
                    }
                    if index < run.cards.count {
                        page(run.cards[index])
                    } else {
                        VStack(alignment: .leading, spacing: 9) {
                            Label("这一页，读完了。", systemImage: "bookmark")
                                .font(.title2.weight(.semibold)).foregroundStyle(IsleColor.ink)
                                .accessibilityAddTraits(.isHeader)
                            Text("读过的句子会留在学习记录里。")
                                .font(.subheadline).foregroundStyle(IsleColor.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(ReadingLayout.inset)
                        .frame(maxWidth: ReadingLayout.textWidth)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 28)
            }
            .onChange(of: index) { _, _ in scroll.scrollTo("reading-top", anchor: .top) }
        }
        .background(IsleColor.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { readingActions }
        .onDisappear { model.stopAudio() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(IsleColor.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private func page(_ card: Sentence) -> some View {
        ReadingPage(card: card) {
            Text(card.topicLabel ?? "随手一句")
                .font(.footnote.weight(.semibold)).foregroundStyle(IsleColor.muted)
            if !isReview || revealed {
                ReadingHeading(text: card.en)
                    .accessibilityIdentifier("study-answer")
                if showingTranslation {
                    Text(card.zh)
                        .font(.body).foregroundStyle(IsleColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("study-translation")
                }
                Text([card.focus, card.level].joined(separator: " · "))
                    .font(.footnote).foregroundStyle(IsleColor.muted)
            } else if let prompt = cue.prompt(for: card) {
                ReadingHeading(text: prompt, isPrompt: true)
                    .accessibilityIdentifier("study-prompt")
            }
            if !isReview || revealed {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { readingTools(card) }
                    VStack(alignment: .leading, spacing: 0) { readingTools(card) }
                }
            } else if cue == .audio {
                SentenceAudioButton(model: model, card: card)
                    .accessibilityIdentifier("play-sentence")
            }
            if isReview && !revealed {
                Text(cue == .audio ? "听完试着复述，再翻开答案。" : "先试着用英语说出来。")
                    .font(.subheadline).foregroundStyle(IsleColor.muted)
            }
        }
    }

    @ViewBuilder private func readingTools(_ card: Sentence) -> some View {
        SentenceAudioButton(model: model, card: card)
            .accessibilityIdentifier("play-sentence")
        Button {
            showingTranslation.toggle()
        } label: {
            Label(showingTranslation ? "收起译文" : "显示译文", systemImage: "character.bubble")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(IsleColor.accent)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toggle-translation")
    }

    private var readingActions: some View {
        VStack(spacing: 0) {
            Rectangle().fill(IsleColor.edge).frame(height: 1)
                .padding(.horizontal, ReadingLayout.inset)
                .frame(maxWidth: ReadingLayout.textWidth)
            Group {
                if index >= run.cards.count || (run.mode == .revisit && run.cards.count <= 1) {
                    Button("回到今日", systemImage: "arrow.left") { finish() }
                        .buttonStyle(StudyActionStyle())
                } else if run.mode == .revisit {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { revisitControls }
                        VStack(spacing: 2) { revisitControls }
                    }
                } else if isReview && !revealed {
                    Button("翻开答案", systemImage: "book") { revealed = true }
                        .buttonStyle(StudyActionStyle())
                        .accessibilityIdentifier("reveal-answer")
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 4) {
                        ratingButtons(run.cards[index])
                    }
                    .frame(maxWidth: 280)
                }
            }
            .frame(maxWidth: ReadingLayout.textWidth)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
        }
        .background(IsleColor.canvas)
    }

    @ViewBuilder private var revisitControls: some View {
        revisitStepButton("上一句", id: "revisit-previous", delta: -1, disabled: index <= 0)
        revisitStepButton("下一句", id: "revisit-next", delta: 1, disabled: index >= run.cards.count - 1)
    }

    private func revisitStepButton(_ title: String, id: String, delta: Int, disabled: Bool) -> some View {
        Button(title) {
            model.stopAudio()
            showingTranslation = false
            index += delta
        }
        .buttonStyle(InkButtonStyle(minimumWidth: 104))
        .opacity(disabled ? 0.38 : 1)
        .disabled(disabled)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func ratingButtons(_ card: Sentence) -> some View {
        ForEach(RecallRating.allCases, id: \.rawValue) { rating in
            Button(rating.label) {
                if model.rate(card, rating) {
                    model.stopAudio()
                    index += 1
                    revealed = false
                    showingTranslation = false
                }
            }
            .buttonStyle(InkButtonStyle(minimumWidth: 104))
            .accessibilityIdentifier("rate-\(rating.rawValue)")
        }
    }
}
