import SwiftUI
import HealthKit
import Combine
import WidgetKit

// MARK: - Data

struct DaySteps: Identifiable {
    let date: Date
    let steps: Int
    var id: Date { date }
}

// Reads steps from Apple Health: today, the last 7 days, and your streak.
@MainActor
final class StepStore: ObservableObject {
    @Published var today = 0
    @Published var todayMeters: Double?   // real distance walked today (Health)
    @Published var week: [DaySteps] = []
    @Published var streak = 0
    @Published var curve: [Double]?   // your usual day, learned from the last 30 days
    @Published var error: String?

    let health = HKHealthStore()
    private let stepType = HKQuantityType(.stepCount)
    private var ready = false
    private var healthToday = 0            // today's steps exactly as Apple Health has saved them
    private let live = LiveSteps()         // + steps counted since Health's last save (see Walking.swift)
    private var liveQuery: HKObserverQuery?

    func start(goal: Int) async {
        #if DEBUG
        if UserDefaults.standard.integer(forKey: "demoSteps") > 0 { await refresh(goal: goal); return }
        #endif
        guard HKHealthStore.isHealthDataAvailable() else {
            error = "Health data isn't available on this device."
            return
        }
        do {
            try await health.requestAuthorization(toShare: [], read: [stepType, WalkDistance.type, HKObjectType.workoutType()])
            ready = true
            live.onChange = { [weak self] extra in
                guard let self else { return }
                self.today = self.healthToday + extra
            }
            startLiveUpdates()
            await refresh(goal: goal)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // While the app is open, re-read Health every time it saves new steps.
    private func startLiveUpdates() {
        guard liveQuery == nil else { return }
        let query = HKObserverQuery(sampleType: stepType, predicate: nil) { [weak self] _, done, _ in
            Task { @MainActor in
                if let self { await self.refresh(goal: Shared.goal) }
            }
            done()
        }
        liveQuery = query
        health.execute(query)
    }

    // App went to the background: stop the live step counter (it restarts on the next refresh).
    func pause() { live.stop() }

    func refresh(goal: Int) async {
        #if DEBUG
        // Simulator testing: launch with `-demoSteps 6400` to fake today's steps (no Health data there).
        let demo = UserDefaults.standard.integer(forKey: "demoSteps")
        if demo > 0 {
            let cal = Calendar.current
            today = demo
            todayMeters = Double(demo) * 0.72
            week = (0..<7).map { i in
                DaySteps(date: cal.date(byAdding: .day, value: i - 6, to: cal.startOfDay(for: .now))!,
                         steps: i == 6 ? demo : [11_200, 8_400, 12_300, 9_900, 13_600, 10_700][i])
            }
            streak = demo >= goal ? 4 : 3
            return
        }
        #endif
        guard ready else { return }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: .now)
        let from = cal.date(byAdding: .day, value: -60, to: todayStart)!
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(
                type: stepType,
                predicate: HKQuery.predicateForSamples(withStart: from, end: .now)),
            options: .cumulativeSum,
            anchorDate: todayStart,
            intervalComponents: DateComponents(day: 1)
        )
        do {
            let collection = try await query.result(for: health)
            var days: [DaySteps] = []
            for offset in (0...60).reversed() {
                let day = cal.date(byAdding: .day, value: -offset, to: todayStart)!
                let n = collection.statistics(for: day)?.sumQuantity()?.doubleValue(for: .count()) ?? 0
                days.append(DaySteps(date: day, steps: Int(n)))
            }
            healthToday = days.last?.steps ?? 0
            await live.follow(health)
            today = healthToday + live.extra
            week = Array(days.suffix(7))

            // Streak: days in a row at goal. Today only counts once you've hit it.
            var past = days
            if let last = past.last, last.steps < goal { past.removeLast() }
            var count = 0
            for d in past.reversed() {
                if d.steps >= goal { count += 1 } else { break }
            }
            streak = count
            todayMeters = await WalkDistance.meters(health, from: todayStart)
            curve = await Pace.learnCurve(from: health)
            // For the home-screen widget: today's steps and the goal, in the shared App Group.
            let shared = Shared.defaults
            shared.set(healthToday, forKey: Shared.stepsKey)
            shared.set(Date.now.timeIntervalSince1970, forKey: Shared.stepsDateKey)
            if let todayMeters { shared.set(todayMeters, forKey: Shared.metersKey) }
            // The watch shows the same streak, week and forecast as the phone.
            shared.set(streak, forKey: Shared.streakKey)
            // So the watch can keep this streak going on days the phone app isn't opened (PhoneStreak).
            shared.set(Date.now.timeIntervalSince1970, forKey: Shared.streakDateKey)
            shared.set(streak - (healthToday >= goal ? 1 : 0), forKey: Shared.streakBaseKey)
            shared.set(week.map { "\($0.steps)" }.joined(separator: ","), forKey: Shared.weekKey)
            shared.set(curve.map { $0.map { "\($0)" }.joined(separator: ",") } ?? "", forKey: Shared.curveKey)
            shared.set(goal, forKey: Shared.goalKey)
            for key in [Shared.avatarKey, Shared.lookKey] {   // the medium widget shows your mini-me
                if let v = UserDefaults.standard.string(forKey: key) { shared.set(v, forKey: key) }
            }
            WidgetCenter.shared.reloadAllTimelines()
            error = nil
            await importWorkouts()   // finished Apple workouts become sessions (Sessions.swift)
            shareTodaysSessions()    // and the watch shows today's sessions too
        } catch {
            self.error = error.localizedDescription
        }
    }
}

extension StepStore {
    // Steps between two times (used for golf rounds).
    func steps(from start: Date, to end: Date = .now) async -> Int {
        let query = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(
                type: stepType,
                predicate: HKQuery.predicateForSamples(withStart: start, end: end)),
            options: .cumulativeSum
        )
        let result = try? await query.result(for: health)
        return Int(result?.sumQuantity()?.doubleValue(for: .count()) ?? 0)
    }
}

// MARK: - Themes

enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark   // old "purpleGold" / "golf" saves fall back to Auto
    var id: String { rawValue }

    var name: String {
        switch self {
        case .system: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    // nil = follow the iPhone's Light/Dark setting
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
    var background: Color {
        switch self {
        case .system: Color(uiColor: .systemBackground)
        case .light: .white
        case .dark: .black
        }
    }
    var ring: Color { .blue }
    var done: Color { .green }
}

// MARK: - Main screen

struct ContentView: View {
    @StateObject private var store = StepStore()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("goal") private var goal = 10_000
    @AppStorage("theme") private var theme: Theme = .system
    @AppStorage("roundStart") private var roundStart: Double = 0
    @AppStorage("avatar") private var avatar: Avatar = .golfer
    @AppStorage("look") private var look: Look = .starter
    @AppStorage("sessionKind") private var sessionKind: SessionKind = .dogWalk
    private let funUnit = FunUnit.walked
    @State private var showSettings = false
    @AppStorage("didSetup") private var didSetup = true
    @AppStorage("appStyle") private var appStyle: AppStyle = .minimal
    @AppStorage(Shared.cozyPaletteKey) private var cozyPalette: CozyPalette = .peach   // redraws when the Cozy colors change
    @State private var tab = "today"
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var retroNumberSize: CGFloat = 60

    private var progress: Double { min(Double(store.today) / Double(goal), 1) }
    private var hitGoal: Bool { store.today >= goal }

    // Pace: assumes you walk between 7am and 10pm (see Pace.swift).
    private var pace: Pace { Pace(steps: store.today, goal: goal, curve: store.curve) }
    private var onPace: Bool { pace.onPace }

    // What your character does: walk with a prop in a session,
    // walk while you walk, celebrate at goal, stand on pace, slump behind.
    private var mood: Mood {
        if roundStart > 0 { return .walk }
        return .everyday(walking: walking.isWalking, hitGoal: hitGoal, onPace: onPace)
    }
    @StateObject private var walking = WalkingDetector()   // walks while you walk (Walking.swift)

    // Tap the ring (same as the watch): the number flips from steps taken to steps left (or steps past your goal),
    // the mini-me does a tiny hop, and after 5 seconds it flips back by itself so a stray tap can't mislead you later.
    #if DEBUG
    @State private var showLeft = UserDefaults.standard.bool(forKey: "demoFlip")   // Simulator: `-demoFlip YES` starts flipped
    #else
    @State private var showLeft = false
    #endif
    @State private var hop = false
    @State private var flipBack: Task<Void, Never>?
    private var ringNumber: Int { showLeft ? abs(goal - store.today) : store.today }
    private var ringLine: String {
        showLeft ? "\(ringNumber == 1 ? "step" : "steps") \(store.today > goal ? "past your goal" : "left to goal")" : "of \(goal.formatted()) steps"
    }
    private func tapRing() {
        withAnimation(.snappy(duration: 0.3)) { showLeft.toggle() }
        withAnimation(.spring(duration: 0.18, bounce: 0.5)) { hop = true }
        flipBack?.cancel()
        let flipped = showLeft
        flipBack = Task {
            try? await Task.sleep(for: .milliseconds(180))
            withAnimation(.spring(duration: 0.3, bounce: 0.6)) { hop = false }
            guard flipped else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { withAnimation(.snappy(duration: 0.3)) { showLeft = false } }
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Today", systemImage: "figure.walk", value: "today") {
                switch appStyle {
                case .cozy: cozyToday.id(cozyPalette)   // redraw right away when you pick new colors
                case .minimal: minimalToday
                case .retro16: retroToday
                }
            }
            Tab("History", systemImage: "calendar", value: "history") { history }
        }
        #if DEBUG
        // Simulator testing: launch with `-startTab history` to open on the History tab.
        .onAppear { if let t = UserDefaults.standard.string(forKey: "startTab") { tab = t } }
        #endif
        .tint(Color.primary)
        .preferredColorScheme(theme.scheme)
        .sheet(isPresented: $showSettings) {
            SettingsView(goal: $goal, theme: $theme, avatar: $avatar, look: $look)
        }
        // First-time setup (Onboarding.swift). Health access is asked there, not here.
        .fullScreenCover(isPresented: Binding(get: { !didSetup }, set: { didSetup = !$0 })) {
            Onboarding(store: store, theme: theme)
        }
        .task { if didSetup { await store.start(goal: goal) } }
        .onChange(of: didSetup) { _, done in
            if done { Task { await store.start(goal: goal) } }
        }
        // Re-read steps every time you come back to the app.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await store.refresh(goal: goal) }
                if didSetup { walking.start() }
            } else if phase == .background {
                walking.stop()
                store.pause()
            }
        }
        .onChange(of: goal) { _, newGoal in
            Task { await store.refresh(goal: newGoal) }
        }
    }

    // Left to goal, pace, forecast, streak (SF Symbols tinted per style).
    private func infoRows(symbols: Bool, tint: Color = Minimal.accent) -> some View {
        return VStack(spacing: 0) {
            InfoRow(icon: "👟", label: hitGoal ? "Goal hit 🎉" : "Left to goal",
                    value: hitGoal ? "+\((store.today - goal).formatted())"
                                   : (goal - store.today).formatted(),
                    symbol: symbols ? (hitGoal ? "checkmark.circle.fill" : "figure.walk") : nil, symbolTint: tint)
            if !hitGoal {
                Divider().padding(.leading, 52)
                InfoRow(icon: onPace ? "✅" : "⏳", label: onPace ? "On pace" : "Behind pace",
                        detail: onPace ? nil : "walk \(pace.catchUpMinutes) min to catch up",
                        value: onPace ? "" : pace.behind.formatted(),
                        valueColor: .orange,
                        symbol: symbols ? "gauge.with.dots.needle.67percent" : nil,
                        symbolTint: onPace ? tint : .orange)
            }
            if let f = pace.forecastRow {
                Divider().padding(.leading, 52)
                InfoRow(icon: "🏁", label: "At this pace", detail: f.detail, value: f.value,
                        symbol: symbols ? "flag.checkered" : nil, symbolTint: tint)
            }
            Divider().padding(.leading, 52)
            InfoRow(icon: "🔥", label: "Streak", value: "\(store.streak) \(store.streak == 1 ? "day" : "days")",
                    symbol: symbols ? "flame.fill" : nil, symbolTint: .orange)
        }
    }

    // Cozy pastel Today: warm cream page, a soft pastel ring, white rounded cards, rounded type.
    private var cozyToday: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack {
                    StartActivityPill(theme: theme)
                    Spacer(minLength: 8)
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill").font(.title3)
                            .foregroundStyle(Cozy.accent)
                            .padding(10)
                            .background(Cozy.card, in: Circle())
                            .shadow(color: Cozy.accent.opacity(0.15), radius: 6, y: 3)
                    }
                    .accessibilityLabel("Settings")
                }
                ringLabel(
                    CozyRing(progress: progress, hitGoal: hitGoal) {
                        VStack(spacing: 2) {
                            miniMe(width: 72, height: 100)
                            Text(ringNumber, format: .number)
                                .contentTransition(.numericText())
                                .font(.system(size: 44, weight: .heavy, design: .rounded).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Text(ringLine)
                                .font(.subheadline.weight(.medium))
                                .opacity(0.7)
                            Text(funUnit.phrase(store.today, meters: store.todayMeters))
                                .font(.footnote)
                                .opacity(0.6)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: 170)
                    }
                    .frame(width: 270, height: 270)
                    .padding(8)
                )
                SessionCard(store: store, theme: theme)   // live activity card (only while one is going): right under the ring, clear of the bar
                if store.week.isEmpty == false && store.week.allSatisfy({ $0.steps == 0 }) {
                    NoStepsHelp()
                }
                infoRows(symbols: true, tint: Cozy.accent)
                    .cozyCard()
                if let error = store.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Cozy.ink)
        .fontDesign(.rounded)
        .background(Cozy.page.ignoresSafeArea())
    }

    // Clean minimal Today: no scene, grouped background, a thick ring and one card of rows.
    private var minimalToday: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack {
                    StartActivityPill(theme: theme)
                    Spacer(minLength: 8)
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape").font(.title2)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .accessibilityLabel("Settings")
                }
                minimalRing
                SessionCard(store: store, theme: theme)   // live activity card (only while one is going): right under the ring, clear of the bar
                if store.week.isEmpty == false && store.week.allSatisfy({ $0.steps == 0 }) {
                    NoStepsHelp()
                }
                infoRows(symbols: true)
                    .minimalCard()
                if let error = store.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Minimal.background.ignoresSafeArea())
    }

    // 16-bit adventure Today: a pixel world with a gold block ring, the big number, then blue menu panels.
    private var retroToday: some View {
        let night = colorScheme == .dark
        let ink = Retro16.text(night: night)
        return ScrollView {
            VStack(spacing: 18) {
                HStack {
                    StartActivityPill(theme: theme)
                    Spacer(minLength: 8)
                    Retro16GearButton { showSettings = true }
                }
                .padding(.bottom, -8)
                ringLabel(
                    VStack(spacing: 10) {
                        Retro16SceneWindow(look: look, avatar: avatar, mood: mood, progress: progress)
                        VStack(spacing: 2) {
                            Text(ringNumber, format: .number)
                                .contentTransition(.numericText())
                                .font(.system(size: min(retroNumberSize, 84), weight: .heavy, design: .rounded).monospacedDigit())
                                .foregroundStyle(ink)
                                .shadow(color: Retro16.textShadow(night: night), radius: 0, x: 2, y: 2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Text(ringLine)
                                .font(.headline)
                                .foregroundStyle(ink.opacity(0.8))
                            Text(funUnit.phrase(store.today, meters: store.todayMeters))
                                .font(.subheadline)
                                .foregroundStyle(ink.opacity(0.7))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .multilineTextAlignment(.center)
                    }
                )
                SessionCard(store: store, theme: theme)   // live activity card (only while one is going): right under the ring, clear of the bar
                if store.week.isEmpty == false && store.week.allSatisfy({ $0.steps == 0 }) {
                    NoStepsHelp()
                }
                infoRows(symbols: true, tint: Retro16.gold)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .retro16Panel()
                if let error = store.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Retro16.page(night: night).ignoresSafeArea())
    }

    private var minimalRing: some View {
        ringLabel(
            MinimalRing(progress: progress) {
                VStack(spacing: 2) {
                    miniMe(width: 72, height: 100)
                    Text(ringNumber, format: .number)
                                .contentTransition(.numericText())
                        .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(ringLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(funUnit.phrase(store.today, meters: store.todayMeters))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: 170)       // stays inside the ring
            }
            .frame(width: 270, height: 270)
        )
    }

    // History: the last 7 days, then every saved session.
    private var history: some View {
        NavigationStack {
            ZStack {
                Group {
                    switch appStyle {
                    case .cozy: Cozy.page
                    case .minimal: Minimal.background
                    case .retro16: Retro16.page(night: colorScheme == .dark)
                    }
                }
                .ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 20) {
                        weekTable
                        SessionHistory(theme: theme)
                    }
                    .padding()
                }
            }
            .id(appStyle == .cozy ? cozyPalette.rawValue : appStyle.rawValue)   // new colors show right away
            .navigationTitle("History")
        }
    }

    // Your mini-me inside the ring.
    private func miniMe(width: CGFloat, height: CGFloat) -> some View {
        CharacterView(avatar: avatar, mood: mood, look: look,
                      prop: roundStart > 0 ? sessionKind.prop : nil)
            .frame(width: width, height: height)
            .offset(y: hop ? -4 : 0)   // tiny hop when you tap the ring: stays clear of the ring
    }

    // VoiceOver reads the ring as one thing: steps, goal, distance. Shared by every style.
    private func ringLabel(_ ring: some View) -> some View {
        ring
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(showLeft
                ? "\(ringNumber.formatted()) \(ringLine). \(funUnit.phrase(store.today, meters: store.todayMeters))."
                : "\(store.today.formatted()) of \(goal.formatted()) steps. \(funUnit.phrase(store.today, meters: store.todayMeters)).")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Shows steps left to your goal for 5 seconds")
            .contentShape(Rectangle())
            .onTapGesture { tapRing() }
            .sensoryFeedback(.impact(weight: .light), trigger: showLeft)
    }

    // Last 7 days, in each style's card.
    @ViewBuilder private var weekTable: some View {
        switch appStyle {
        case .cozy:
            weekContent.padding().background(Cozy.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .shadow(color: Cozy.accent.opacity(0.12), radius: 14, y: 6)
        case .minimal:
            weekContent.padding().background(Minimal.card, in: RoundedRectangle(cornerRadius: 22))
        case .retro16:
            weekContent.padding(20).retro16Panel()
        }
    }

    // A summary row, then one line per day (newest first).
    private var weekContent: some View {
        let days = Array(store.week.reversed())
        let daysHit = store.week.filter { $0.steps >= goal }.count
        let average = store.week.isEmpty ? 0 : store.week.map(\.steps).reduce(0, +) / store.week.count

        return VStack(alignment: .leading, spacing: 14) {
            Text("Last 7 days").font(.title2.weight(.bold))

            HStack(spacing: 0) {
                BigNumber(value: average.formatted(), label: "Daily average", color: appStyle == .cozy ? Cozy.accent : .primary)
                Divider().frame(height: 60)
                BigNumber(value: "\(daysHit) of \(store.week.count)", label: "Days at goal",
                          color: appStyle == .retro16 ? Retro16.gold : appStyle == .minimal ? Minimal.accent : Cozy.doneDeep)
            }
            .padding(.vertical, 8)

            // One row per day: date, a bar with a tiny you on it, and the steps.
            ForEach(days) { day in
                let hit = day.steps >= goal
                let isToday = Calendar.current.isDateInToday(day.date)
                Divider()
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(isToday ? "Today" : day.date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.body.weight(.semibold))
                        Text(day.date, format: .dateTime.month(.abbreviated).day())
                            .font(.subheadline)
                            .foregroundStyle(Color.primary.opacity(0.6))
                    }
                    .frame(width: 64, alignment: .leading)
                    if appStyle == .retro16 {
                        Retro16DayBar(fraction: min(Double(day.steps) / Double(goal), 1), look: look, avatar: avatar,
                                      mood: hit ? .celebrate : isToday ? .walk : .slump)
                    } else {
                        MiniBar(fraction: min(Double(day.steps) / Double(goal), 1),
                                color: appStyle == .minimal ? Minimal.accent.opacity(hit ? 1 : 0.55)
                                                        : (hit ? Cozy.done : Cozy.end.opacity(0.75)),
                                avatar: avatar, look: look,
                                mood: hit ? .celebrate : isToday ? .walk : .slump)
                    }
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(day.steps.formatted())
                            .font(.title3.weight(.semibold).monospacedDigit())
                        Text(hit ? "\(funUnit.goalFlag) goal" : "\((goal - day.steps).formatted()) short")
                            .font(.subheadline)
                            .foregroundStyle(hit ? Color.primary.opacity(0.6) : Color.orange)
                    }
                    .frame(width: 92, alignment: .trailing)
                }
                // VoiceOver: "Wednesday, 10,319 steps, goal hit" instead of reading each piece.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(isToday ? "Today" : day.date.formatted(.dateTime.weekday(.wide))), "
                                    + "\(day.steps.formatted()) steps, "
                                    + (hit ? "goal hit" : "\((goal - day.steps).formatted()) short"))
            }
        }
    }
}

// Shown when Apple Health has no steps at all this week: new phone, or Health access turned off.
struct NoStepsHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No steps from Apple Health yet").font(.headline)
            Text("Just installed OnPace? Walk a little and they'll show up. Still 0? Open the Settings app → Health → Data Access & Devices → OnPace, and turn everything on.")
                .font(.subheadline)
                .foregroundStyle(Color.primary.opacity(0.75))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}

// A label on the left and a number on the right (main screen card).
struct InfoRow: View {
    let icon: String
    let label: String
    var detail: String? = nil
    let value: String
    var valueColor: Color = .primary
    var symbol: String? = nil          // SF Symbol instead of the emoji (Clean minimal)
    var symbolTint: Color = .secondary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Very large text: number goes under the label so nothing wraps mid-word.
        let stacked = typeSize.isAccessibilitySize
        HStack(alignment: stacked ? .top : .center, spacing: 14) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(symbolTint)
                } else {
                    Text(icon).font(.title2)
                }
            }
            .frame(width: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.title3)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(Color.primary.opacity(0.6))
                }
                if stacked && !value.isEmpty { valueText }
            }
            if !stacked {
                Spacer(minLength: 8)
                valueText
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    private var valueText: some View {
        Text(value)
            .font(.title2.weight(.bold).monospacedDigit())
            .foregroundStyle(valueColor)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

// A big colored number with a small label under it (history header).
struct BigNumber: View {
    let value: String
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(color)
            Text(label).font(.subheadline).foregroundStyle(Color.primary.opacity(0.6))
        }
        .frame(maxWidth: .infinity)
    }
}

// A segmented progress bar for each day in the table: 10 blocks, each 10% of the goal,
// with an optional tiny character standing where the filled part ends.
struct MiniBar: View {
    let fraction: Double
    let color: Color
    var avatar: Avatar? = nil
    var look: Look? = nil
    var mood: Mood = .walk

    private let blocks = 10
    private let gap: CGFloat = 2

    var body: some View {
        GeometryReader { g in
            let blockWidth = (g.size.width - gap * CGFloat(blocks - 1)) / CGFloat(blocks)
            let filled = fraction * Double(blocks)              // e.g. 6.4 blocks
            let full = Int(filled)
            let partial = filled - Double(full)
            // Where the filled part ends, counting the gaps between blocks.
            let end = CGFloat(full) * (blockWidth + gap) + CGFloat(partial) * blockWidth
            ZStack(alignment: .leading) {
                HStack(spacing: gap) {
                    ForEach(0..<blocks, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.primary.opacity(0.12))
                            .overlay(alignment: .leading) {
                                // Full blocks fill all the way; the last one fills partly.
                                let share = i < full ? 1 : (i == full ? partial : 0)
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(color)
                                    .frame(width: blockWidth * CGFloat(share))
                            }
                            .frame(width: blockWidth, height: 8)
                    }
                }
                if let avatar {
                    CharacterView(avatar: avatar, mood: mood, look: look)
                        .frame(width: 24, height: 34)
                        .position(x: min(max(end, 12), g.size.width - 12),
                                  y: g.size.height / 2 - 13)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: avatar == nil ? 8 : 40)
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let detail: String

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(Color.primary.opacity(0.7))
            Text(value).font(.title.weight(.bold))
            Text(detail).font(.subheadline).foregroundStyle(Color.primary.opacity(0.7))
                .lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 4)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Settings (tap the gear)

struct SettingsView: View {
    @Binding var goal: Int
    @Binding var theme: Theme
    @Binding var avatar: Avatar
    @Binding var look: Look
    @AppStorage("importWorkouts") private var importWorkouts = true
    @AppStorage("didSetup") private var didSetup = true
    @AppStorage("appStyle") private var appStyle: AppStyle = .minimal
    @AppStorage(Shared.cozyPaletteKey) private var cozyPalette: CozyPalette = .peach   // redraws when the Cozy colors change
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Daily goal") {
                    Stepper("\(goal.formatted()) steps", value: $goal, in: 2_000...30_000, step: 500)
                }
                // Style gets its own section near the top, every choice visible (people missed it in a menu).
                Section {
                    Picker("App style", selection: $appStyle) {
                        ForEach(AppStyle.allCases) { style in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(style.name)
                                Text(style.blurb).font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(style)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if appStyle == .cozy {
                        // Cozy pastel colors: a row of little rings to tap.
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Colors: \(cozyPalette.name)").font(.subheadline)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
                                ForEach(CozyPalette.allCases) { p in
                                    Button { cozyPalette = p } label: {
                                        Circle()
                                            .stroke(AngularGradient(colors: p.swatch.map { Color(red: $0.0, green: $0.1, blue: $0.2) } + [Color(red: p.swatch[0].0, green: p.swatch[0].1, blue: p.swatch[0].2)],
                                                                    center: .center), lineWidth: 7)
                                            .frame(width: 34, height: 34)
                                            .padding(5)
                                            .overlay(Circle().stroke(Color.primary, lineWidth: p == cozyPalette ? 2.5 : 0))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(p.name)
                                    .accessibilityAddTraits(p == cozyPalette ? .isSelected : [])
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("App style")
                } footer: {
                    Text("Changes how the whole app looks, on your iPhone and Apple Watch.")
                }
                Section("Light or dark") {
                    Picker("Light or dark", selection: $theme) {
                        ForEach(Theme.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Section("Character") {
                    NavigationLink {
                        CharacterBuilder(avatar: $avatar, look: $look)
                    } label: {
                        HStack(spacing: 12) {
                            CharacterView(avatar: avatar, mood: .walk, look: look)
                                .frame(width: 40, height: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Build your mini-me")
                                Text("Outfit, skin tone, hair, beard, glasses, colors")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    Toggle("Add workouts automatically", isOn: $importWorkouts)
                } header: {
                    Text("Apple Workout app")
                } footer: {
                    Text("When you end a walk, run, hike, strength or golf workout in Apple's Workout app, it shows up here as a session with its steps.")
                }
                Section {
                    Button("Show setup again") {
                        dismiss()
                        // Wait for Settings to close before setup covers the screen.
                        Task {
                            try? await Task.sleep(for: .milliseconds(500))
                            didSetup = false
                        }
                    }
                } footer: {
                    Text("Walks you through Health access, goal and mini-me again. Your steps and sessions stay.")
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview { ContentView() }
