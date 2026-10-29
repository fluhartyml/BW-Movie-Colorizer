//
//  ContentView.swift
//  BWMovieColorizer
//
//  One screen: the picture being made, the Preview and Reframe toggles in the middle, the progress ring, the queue.
//
// REM  HIS LAYOUT, 2026-10-28:
// REM  · Preview toggle "in an obvious position" — "i imagine the toggle is in the middle of the closed screen." On =
// REM    the colorized video plays as it is made; off = no video. It can change any time: it only changes what you see.
// REM  · Wide screens show the black-and-white and the color side by side — "with an iphone duo closed it shows the
// REM    colorized and open it can show side by side." Going by width covers the foldable, the iPad and the Mac. Whether
// REM    the fold itself should also act as a toggle waits until he has the phone in hand (design note, Open).
// REM  · Reframe toggle next to Preview, dimmed while a video converts — his "yes", so a flip can't change a file
// REM    halfway through.
// REM  · "a tatus ring or pie chart so the user sees movement maybe a spinny thing ... saying working. . . with animated
// REM    dots."
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(QueueStore.self) private var queue
    @AppStorage("previewOn") private var previewOn = true
    @AppStorage("titleCardsOn") private var titleCardsOn = true
    @AppStorage("widescreenOn") private var widescreenOn = true
    @State private var picking = false
    @State private var folderFor: QueueItem?
    @State private var choosingFolder = false
    /// Movies just picked, waiting for the folder their color copies go to.
    @State private var pendingMovies: [URL] = []
    @State private var showAbout = false
    /// The movie whose color sliders are open.
    @State private var adjusting: UUID?

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 24) {
                        if previewOn, queue.isRunning { PreviewPane(wide: geo.size.width >= 700) }
                        toggles
                        if queue.isRunning || queue.current != nil { WorkingStatus() }
                        controls
                        QueueList(folderFor: Binding(get: { folderFor },
                                                     set: { folderFor = $0; if $0 != nil { choosingFolder = true } }),
                                  adjusting: $adjusting)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
            }
            .font(.appBody)
            .navigationTitle("B&W Movie Colorizer")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showAbout = true } label: { Label("About", systemImage: "info.circle") }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.movie, .folder], allowsMultipleSelection: true) { result in
            // REM: His design 2026-10-29 — "lets do the quicktime workflow", "it needs to be a batch": after the movies
            // are picked, ONE folder window asks where the color copies go; no file name is typed.
            if case .success(let urls) = result, !urls.isEmpty {
                pendingMovies = urls
                // The first panel has to finish closing before the second can open.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { choosingFolder = true }
            }
        }
        // REM: The panel's own "closed" signal arrives BEFORE its result, so folderFor must not be the
        // isPresented flag — clearing it on close threw his pick away (build 8: "i click it and it closes
        // and nothing happens"). The flag is its own state; folderFor is cleared only after the result.
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                if !pendingMovies.isEmpty {
                    // One movie added → its color sliders open; a folder of many doesn't open one sheet after another.
                    let added = queue.add(pendingMovies, saveTo: url)
                    if added.count == 1 { adjusting = added[0] }
                } else if let item = folderFor {
                    queue.grantFolder(url, for: item)
                }
            }
            pendingMovies = []
            folderFor = nil
        }
        .fileDialogMessage(pendingMovies.isEmpty ? "" : "Where should the color copies go?")
        .fileDialogConfirmationLabel(pendingMovies.isEmpty ? "Open" : "Save Here")
        .sheet(isPresented: Binding(get: { adjusting != nil }, set: { if !$0 { adjusting = nil } })) {
            if let adjusting {
                NavigationStack { ColorAdjustView(itemID: adjusting) }
            }
        }
        .sheet(isPresented: $showAbout) {
            NavigationStack {
                AboutView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showAbout = false } } }
            }
        }
        .onAppear { queue.previewOn = previewOn; queue.titleCardsOn = titleCardsOn; queue.widescreenOn = widescreenOn }
        .onChange(of: titleCardsOn) { queue.titleCardsOn = titleCardsOn }
        .onChange(of: previewOn) { queue.previewOn = previewOn }
        .onChange(of: widescreenOn) { queue.widescreenOn = widescreenOn }
    }

    private var toggles: some View {
        HStack(spacing: 32) {
            Toggle(isOn: $previewOn) { Label("Preview", systemImage: "play.rectangle") }
            // REM: His design 2026-10-29 — "a title anamorphic, and next line 4:3 ( 0) 16:9". Replaces Reframe.
            VStack(spacing: 4) {
                Label("Anamorphic", systemImage: "rectangle.expand.vertical").font(.appHeadline)
                HStack(spacing: 10) {
                    Text("4:3")
                    Toggle("Output shape", isOn: $widescreenOn).labelsHidden()
                    Text("16:9")
                }
                .font(.appDetail)
                .accessibilityElement(children: .combine)
                .accessibilityValue(widescreenOn ? "16:9" : "4:3")
            }
            .disabled(queue.isRunning)
            .help("Every color copy comes out this shape. A movie of the other shape is stretched or squeezed to fit, gently in the middle and more at the sides, and black bars are trimmed off first.")
            // REM: His idea 2026-10-29 — cards kept in their own color, redrawn sharp, story cards read aloud.
            // His label, 2026-10-29: "title cards, narration" — "the comma was a new line": Narration under Title Cards.
            Toggle(isOn: $titleCardsOn) {
                Label {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Title Cards")
                        Text("Narration")   // same size and weight as Title Cards (his ask, build 16)
                    }
                } icon: { Image(systemName: "text.bubble") }
            }
                .disabled(queue.isRunning)
                .help("Keeps title cards in their own color, redraws their words sharp, and reads story and dialogue cards aloud in a British voice. Credits are not read.")
        }
        // Switches on every device — the Mac would otherwise draw checkboxes. His "yes make them switches", 2026-10-28.
        .toggleStyle(.switch)
        .font(.appHeadline)
        .fixedSize()
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button { picking = true } label: { Label("Add Videos or a Folder", systemImage: "plus") }
                .buttonStyle(.bordered)
            if queue.isRunning {
                Button(role: .destructive) { queue.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(.bordered)
            } else {
                Button { queue.start() } label: { Label("Start", systemImage: "paintpalette") }
                    .buttonStyle(.borderedProminent)
                    .disabled(!queue.hasWaiting)
            }
        }
        .font(.appHeadline)
    }
}

/// The newest finished frame — beside its black-and-white original on a wide screen.
private struct PreviewPane: View {
    @Environment(QueueStore.self) private var queue
    let wide: Bool

    var body: some View {
        HStack(spacing: 12) {
            if wide { frame(queue.previewOriginal, label: "Black and white") }
            frame(queue.previewColor, label: "Colorized")
        }
        .frame(maxHeight: wide ? 420 : 300)
    }

    private func frame(_ image: CGImage?, label: String) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Rectangle().fill(.black)
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }
            .aspectRatio(image.map { CGFloat($0.width) / CGFloat($0.height) } ?? 4 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if wide { Text(label).font(.appDetail).foregroundStyle(.secondary) }
        }
    }
}

/// The ring that fills as the movie is made, and a spinner saying Working with dots that move.
private struct WorkingStatus: View {
    @Environment(QueueStore.self) private var queue

    var body: some View {
        HStack(spacing: 28) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 14)
                Circle()
                    .trim(from: 0, to: queue.progress)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: queue.progress)
                Text(String(format: "%.1f%%", (queue.progress * 1000).rounded(.down) / 10)).font(.appPercent)
            }
            .frame(width: 140, height: 140)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ProgressView()
                    WorkingDots(text: queue.current?.status == .saving ? "Saving" : "Working")
                }
                .font(.appHeadline)
                if let current = queue.current { Text(current.name).font(.appDetail).foregroundStyle(.secondary).lineLimit(2) }
                if let scanning = queue.scanning {
                    // Before colorizing, the movie is read once for its title cards (TitleCards.scan).
                    Text("Reading the title cards · \(Int(scanning * 100))%").font(.appDetail).monospacedDigit()
                } else if queue.totalFrames > 0 {
                    // REM  HIS CATCH, 2026-10-28: a 68-minute film sat at "0%" for minutes and looked frozen. The frame count
                    // REM  moves with every frame, and the time left comes from the pace so far (progress_must_prove_it_is_alive).
                    Text(frameLine).font(.appDetail).monospacedDigit()
                }
            }
        }
    }
}

private extension WorkingStatus {
    var frameLine: String {
        var line = "Frame \(queue.framesDone.formatted()) of \(queue.totalFrames.formatted())"
        if let left = queue.secondsLeft {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = left >= 3600 ? [.hour, .minute] : [.minute]
            formatter.unitsStyle = .full
            formatter.maximumUnitCount = 2
            line += " · about \(formatter.string(from: max(60, left)) ?? "") left"
        }
        return line
    }
}

/// "Working" followed by dots that count up and start again.
private struct WorkingDots: View {
    let text: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let count = Int(context.date.timeIntervalSinceReferenceDate * 2) % 4
            Text(text + String(repeating: ".", count: count) + String(repeating: " ", count: 3 - count))
                .monospaced()
        }
    }
}

private struct QueueList: View {
    @Environment(QueueStore.self) private var queue
    @Binding var folderFor: QueueItem?
    @Binding var adjusting: UUID?

    #if os(macOS)
    private static let fileApp = "Finder"
    #else
    private static let fileApp = "the Files app"
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Queue").font(.appHeadline)
                Spacer()
                if queue.items.contains(where: { $0.status == .done }) {
                    Button("Clear Finished") { queue.clearFinished() }.font(.appDetail)
                }
            }
            if queue.items.isEmpty {
                // REM: The Mac's file app is Finder; Files is iPhone/iPad (his build-10 support-figure shakedown).
                Text("Add black-and-white movies from \(Self.fileApp) — one movie, several, or a folder; a network or USB drive works. Then choose the folder the color copies go to; each is saved with “(Colorized)” added to its name.")
                    .foregroundStyle(.secondary)
            }
            ForEach(queue.items) { item in row(item) }
        }
        .frame(maxWidth: 900, alignment: .leading)
    }

    private func row(_ item: QueueItem) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol(item.status))
                .font(.system(size: 24))
                .foregroundStyle(color(item.status))
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.status == .done ? (item.savedName ?? item.name) : item.name)
                Text(describe(item)).font(.appDetail).foregroundStyle(.secondary)
                if item.status == .needsFolder {
                    Button("Choose Folder…") { folderFor = item }.font(.appDetail)
                }
                if queue.canAdjust(item) {
                    HStack(spacing: 12) {
                        Button("Adjust Color…") { adjusting = item.id }.font(.appDetail)
                        if item.colors != nil { Text("Color adjusted").font(.appDetail).foregroundStyle(.secondary) }
                    }
                }
            }
            Spacer()
            if item.status != .working, item.status != .saving {
                Button { queue.remove(item) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove from queue")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }

    private func describe(_ item: QueueItem) -> String {
        // REM: A done row never shows an old message (build 9 kept "Choose this video's folder…").
        // REM: His ask 2026-10-29: "\"folder you chose\" should be the path the file was actually saved to".
        if item.status == .done {
            guard let saved = item.savedBookmark.flatMap({ Bookmarks.resolve($0) }) else { return "Saved" }
            return "Saved in " + (saved.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        }
        if let message = item.message { return message }
        switch item.status {
        case .waiting: return "Waiting"
        case .working: return "Colorizing"
        case .saving: return "Saving to the folder you chose"
        case .needsFolder, .waitingForFolder: return "Waiting to be saved"
        case .done: return "Saved next to the original"
        case .failed: return "Couldn't be colorized"
        case .stopped: return "Stopped"
        }
    }

    private func symbol(_ status: QueueItem.Status) -> String {
        switch status {
        case .waiting: "clock"
        case .working, .saving: "paintpalette.fill"
        case .needsFolder: "folder.badge.questionmark"
        case .waitingForFolder: "arrow.clockwise"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .stopped: "stop.circle"
        }
    }

    private func color(_ status: QueueItem.Status) -> Color {
        switch status {
        case .done: .green
        case .failed: .orange
        case .working, .saving: .accentColor
        default: .secondary
        }
    }
}
