//
//  QueueStore.swift
//  BWMovieColorizer
//
//  The queue: the videos waiting, the one working, and where each finished copy went. Kept on disk, so it survives a
//  relaunch.
//
// REM  HIS DESIGN, 2026-10-28:
// REM  · "i would queue up black and white videos and let it run over night." One at a time, in order.
// REM  · "the video file would have to be accessable by the files app so it can either be on a network drive or a usb c
// REM    external thumbdrive." Files come from the system file picker; bookmarks keep access across the night.
// REM  · "same folder as the original with (Colorized) appended" — Movie.mp4 → Movie (Colorized).mp4.
// REM  · "process it on device and then move it to the original folder" — written to the app's own storage, copied next
// REM    to the original only when finished. If the folder can't be reached then, the file waits and is tried again
// REM    every minute. An existing file of that name is never overwritten.
// REM  · "a notification when the queue is done maybe opens the finder to the new file" (NotificationRelay).
// REM  Choosing a FOLDER gives the app permission to save into it; choosing single files from a drive may not, and then
// REM  the app asks for the folder once, when the copy is ready.
//

import CoreGraphics
import Foundation
import Observation
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct QueueItem: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case waiting, working, saving, needsFolder, waitingForFolder, done, failed, stopped }

    let id: UUID
    var name: String
    var fileBookmark: Data
    var folderBookmark: Data?
    var status: Status = .waiting
    var message: String?
    /// The finished file in the app's own storage while it waits to be moved.
    var localFile: String?
    /// Where the color copy was saved, for the list and the notification.
    var savedName: String?
    var savedBookmark: Data?
    /// The finished pieces of the color picture so far (MovieJob) — what Start picks up from.
    var pieces: [Piece]?
    /// Where the reframe crop was at the end of the last piece.
    var cropTop: Int?
    /// Reframe as it was when this video started — kept for the rest of it, so a resumed movie is all one shape.
    var reframe: Bool?
    /// The color sliders chosen for this video (ColorAdjustView); nil is Normal. Fixed once it starts, like Reframe.
    var colors: ColorAdjustments?
    /// Title cards on or off as it was when this video started — fixed for the rest of it, like Reframe.
    var titleCards: Bool?
    /// Anamorphic output shape as it was when this video started: true 16:9, false 4:3. Nil on a movie started before it.
    var widescreen: Bool?
    /// The cards to read aloud, found so far (TitleCards) — kept so a resumed movie still reads the early ones.
    var spoken: [SpokenCard]?

    var colorizedName: String {
        let url = URL(fileURLWithPath: name)
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        return url.deletingPathExtension().lastPathComponent + " (Colorized)." + ext
    }
}

@MainActor
@Observable
final class QueueStore {
    private(set) var items: [QueueItem] = []
    private(set) var progress: Double = 0
    private(set) var framesDone = 0
    /// While a movie's title cards are being read before colorizing: how far through (0…1).
    private(set) var scanning: Double?
    private(set) var totalFrames = 0
    /// Recent (time, frame) readings — the time left comes from the last minute's pace, not from the start, which
    /// included loading the model. His catch, 2026-10-28: the screen said 12½ hours when the measured pace meant 6½.
    @ObservationIgnored private var paceSamples: [(Date, Int)] = []
    private(set) var previewColor: CGImage?
    private(set) var previewOriginal: CGImage?
    private(set) var isRunning = false
    /// Read by the running job once per frame.
    var previewOn = true { didSet { previewFlag.value = previewOn } }
    /// Preview on/off as the running job reads it — from its own thread, so it can't touch the store itself.
    @ObservationIgnored private let previewFlag = LockedFlag(true)
    var titleCardsOn = true
    var widescreenOn = true

    @ObservationIgnored private var job: MovieJob?
    @ObservationIgnored private var colorizer: Colorizer?
    @ObservationIgnored private var retryTimer: Timer?
    #if os(macOS)
    @ObservationIgnored private var activity: NSObjectProtocol?
    #endif

    var current: QueueItem? { items.first { $0.status == .working || $0.status == .saving } }
    /// Seconds left on the current video at the recent pace — nil until there are 20 seconds of pace to go by.
    var secondsLeft: Double? {
        guard let oldest = paceSamples.first, let newest = paceSamples.last, totalFrames > framesDone else { return nil }
        let seconds = newest.0.timeIntervalSince(oldest.0), frames = newest.1 - oldest.1
        guard seconds >= 20, frames > 0 else { return nil }
        return seconds / Double(frames) * Double(totalFrames - framesDone)
    }

    private func notePace(_ frame: Int) {
        let now = Date()
        paceSamples.append((now, frame))
        paceSamples.removeAll { now.timeIntervalSince($0.0) > 60 }
    }

    /// Something Start would pick up. A STOPPED video counts — start() turns it back to waiting. Build 7 caught it: after
    /// Stop, Start was grayed out and the movie couldn't be resumed from the window.
    var hasWaiting: Bool { items.contains { $0.status == .waiting || $0.status == .stopped } }

    init() {
        load()
        // A job that was running when the app last quit carries on from its last finished piece.
        for i in items.indices where items[i].status == .working || items[i].status == .saving {
            items[i].status = .waiting
            items[i].message = (items[i].pieces?.isEmpty ?? true) ? nil : "The app closed while this was colorizing. Start picks up where it left off."
        }
        save()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.retrySaving() }
        }
        retrySaving()
    }

    // MARK: Adding

    /// Adds the picked videos, or every video in a picked folder, to be saved in `destination`. Returns the ones newly in the queue.
    @discardableResult
    func add(_ urls: [URL], saveTo destination: URL) -> [UUID] {
        let before = Set(items.map(\.id))
        let destScoped = destination.startAccessingSecurityScopedResource()
        defer { if destScoped { destination.stopAccessingSecurityScopedResource() } }
        let destMark = Bookmarks.make(destination)
        // Copies already in the destination — a movie whose color copy is there is skipped, never overwritten.
        let alreadyThere = Set(((try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []))
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let contents = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentTypeKey],
                                                                             options: [.skipsHiddenFiles])) ?? []
                for file in contents.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
                where Self.isVideo(file) && !file.lastPathComponent.contains("(Colorized)") {
                    var item = QueueItem(id: UUID(), name: file.lastPathComponent, fileBookmark: Bookmarks.make(file) ?? Data(), folderBookmark: destMark)
                    if alreadyThere.contains(item.colorizedName) { continue }   // already colorized
                    if item.fileBookmark.isEmpty { item.status = .failed; item.message = "This file couldn't be opened." }
                    append(item)
                }
            } else if let mark = Bookmarks.make(url) {
                let item = QueueItem(id: UUID(), name: url.lastPathComponent, fileBookmark: mark, folderBookmark: destMark)
                if alreadyThere.contains(item.colorizedName) { continue }
                append(item)
            }
        }
        save()
        return items.map(\.id).filter { !before.contains($0) }
    }

    private func append(_ item: QueueItem) {
        // The same file twice is one entry.
        if items.contains(where: { $0.name == item.name && $0.status != .done && $0.status != .failed }) { return }
        items.append(item)
    }

    private static func isVideo(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .movie) == true
    }

    func remove(_ item: QueueItem) {
        guard item.status != .working, item.status != .saving else { return }
        if let local = item.localFile { try? FileManager.default.removeItem(at: Self.workFolder.appendingPathComponent(local)) }
        removePieces(item.pieces)
        items.removeAll { $0.id == item.id }
        save()
    }

    private func removePieces(_ pieces: [Piece]?) {
        for piece in pieces ?? [] { try? FileManager.default.removeItem(at: Self.workFolder.appendingPathComponent(piece.file)) }
    }

    // MARK: Color

    /// The sliders can change until the video starts — after that it would be two colors in one movie.
    func canAdjust(_ item: QueueItem) -> Bool {
        (item.status == .waiting || item.status == .stopped) && (item.pieces ?? []).isEmpty
    }

    func setColors(_ colors: ColorAdjustments, for id: UUID) {
        guard let i = index(id), canAdjust(items[i]) else { return }
        items[i].colors = colors.isNormal ? nil : colors
        save()
    }

    func item(_ id: UUID) -> QueueItem? { items.first { $0.id == id } }

    func clearFinished() {
        items.removeAll { $0.status == .done }
        save()
    }

    /// Gives a waiting copy the folder it should be saved into.
    func grantFolder(_ folder: URL, for item: QueueItem) {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        guard let i = index(of: item) else { return }
        // REM: Never fail silently here — a pick that does nothing is what he hit on build 8.
        guard let mark = Bookmarks.make(folder) else {
            items[i].message = "That folder couldn't be used. Choose Folder… again, or pick another folder."
            save()
            return
        }
        items[i].folderBookmark = mark
        items[i].status = .saving
        save()
        Task { await moveIntoPlace(items[i].id, reveal: true) }
    }

    // MARK: Running

    func start() {
        guard !isRunning else { return }
        for i in items.indices where items[i].status == .stopped { items[i].status = .waiting }
        isRunning = true
        keepAwake(true)
        NotificationRelay.askPermission()
        Task { await runQueue() }
    }

    func stop() {
        job?.cancel()
        isRunning = false
    }

    private func runQueue() async {
        var finished = 0
        var saved: [UUID] = []
        while isRunning, let next = items.first(where: { $0.status == .waiting }) {
            if await colorize(next.id) { finished += 1 }
            if item(next.id)?.status == .done { saved.append(next.id) }
        }
        // REM: His "it opens when the batch is finished" — one Finder window, every color copy selected.
        if isRunning { reveal(saved) }
        let wasRunning = isRunning
        isRunning = false
        keepAwake(false)
        previewColor = nil
        previewOriginal = nil
        if wasRunning, finished > 0 {
            let last = items.last { $0.status == .done }
            NotificationRelay.queueDone(count: finished, lastSaved: last?.savedBookmark)
        }
    }

    /// Colorizes one item; true when its copy was made.
    private func colorize(_ id: UUID) async -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return false }
        items[i].status = .working
        items[i].message = nil
        progress = 0
        framesDone = 0
        totalFrames = 0
        paceSamples = []
        // A movie begun before Anamorphic keeps its Reframe setting; anything new gets the Anamorphic shape.
        if items[i].reframe == nil && (items[i].pieces ?? []).isEmpty { items[i].reframe = false }
        if items[i].widescreen == nil && (items[i].pieces ?? []).isEmpty { items[i].widescreen = widescreenOn }
        if items[i].titleCards == nil { items[i].titleCards = titleCardsOn }
        save()

        guard let source = Bookmarks.resolve(items[i].fileBookmark) else {
            return fail(id, "This video can't be reached. Is its drive connected?")
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        // Room on the device for the new file?
        let needed = await MovieJob.estimatedBytes(for: source)
        if let free = try? Self.workFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           needed > 0, free < needed + 500_000_000 {
            return fail(id, "There isn't enough free space on this device to make the color copy (about \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) needed).")
        }

        do {
            if colorizer == nil { colorizer = try Colorizer() }
        } catch {
            return fail(id, error.localizedDescription)
        }
        guard let colorizer else { return false }

        let item = items[i]
        let job = MovieJob(source: source, workFolder: Self.workFolder, reframe: item.reframe ?? false, widescreen: item.widescreen,
                           adjustments: item.colors ?? .normal, titleCards: item.titleCards ?? titleCardsOn,
                           spoken: item.spoken ?? [], pieces: item.pieces ?? [], cropTop: item.cropTop)
        // Read on the job's thread, so through the lock — not the main-actor store (that crashed, 2026-10-28).
        let flag = previewFlag
        job.wantsPreview = { flag.value }
        job.onProgress = { [weak self] update in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scanning = update.scanning
                    self.progress = update.fraction
                    self.framesDone = update.framesDone
                    self.totalFrames = update.totalFrames
                    self.notePace(update.framesDone)
                    if let color = update.colorized {
                        self.previewColor = color
                        self.previewOriginal = update.original
                    }
                }
            }
        }
        // Each finished piece is written down at once — that is what survives a Stop, a crash or a closed app.
        // Synchronous, so the store's list and the job's list never disagree (the job's thread waits a moment for main).
        job.onPiece = { [weak self] piece, top, spoken in
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    guard let self, let i = self.index(id) else { return }
                    self.items[i].pieces = (self.items[i].pieces ?? []) + [piece]
                    self.items[i].cropTop = top
                    self.items[i].spoken = spoken.isEmpty ? nil : spoken
                    self.save()
                }
            }
        }
        self.job = job

        do {
            try await Task.detached(priority: .userInitiated) { try await job.makePieces(colorizer: colorizer) }.value
        } catch JobError.stopped {
            self.job = nil
            if let i = index(id) {
                items[i].status = .stopped
                let percent = Int((progress * 100).rounded(.down))
                items[i].message = "Stopped at \(percent)% — Start picks up where it left off."
            }
            save()
            return false
        } catch {
            self.job = nil
            return fail(id, error.localizedDescription)
        }
        self.job = nil

        // Every piece is made: join them with the original's sound and subtitles into the finished file.
        guard let i = index(id) else { return false }
        items[i].status = .saving
        items[i].pieces = job.pieces
        save()
        let localName = id.uuidString + "." + (URL(fileURLWithPath: items[i].colorizedName).pathExtension)
        let local = Self.workFolder.appendingPathComponent(localName)
        let pieces = job.pieces
        let notes: [String]
        do {
            var made = try await MovieJob.assemble(source: source, pieces: pieces, workFolder: Self.workFolder, into: local)
            // The story and dialogue cards, read aloud over the film's own sound.
            if let note = await Narration.mix(job.spoken, into: local, workFolder: Self.workFolder) { made.append(note) }
            notes = made
        } catch {
            // The pieces are kept, so nothing is lost; Start tries the join again.
            if let i = index(id) { items[i].status = .stopped; items[i].message = "Joining the pieces failed (\(error.localizedDescription)). Start tries again." }
            save()
            return false
        }
        removePieces(pieces)
        guard let i = index(id) else { return false }
        items[i].pieces = nil
        items[i].localFile = localName
        items[i].message = notes.isEmpty ? nil : notes.joined(separator: " ")
        save()
        await moveIntoPlace(id)
        return true
    }

    private func fail(_ id: UUID, _ why: String) -> Bool {
        if let i = index(id) { items[i].status = .failed; items[i].message = why }
        save()
        return false
    }

    // MARK: Moving the finished file to the folder he chose

    /// `reveal`: he just picked the folder by hand, so open it with the color copy selected.
    private func moveIntoPlace(_ id: UUID, reveal: Bool = false) async {
        guard let i = index(id), let localName = items[i].localFile else { return }
        let local = Self.workFolder.appendingPathComponent(localName)
        let item = items[i]

        // The folder: the one he picked, or else the original's own folder.
        var folder: URL?
        var folderScoped = false
        if let mark = item.folderBookmark, let url = Bookmarks.resolve(mark) {
            folder = url
            folderScoped = url.startAccessingSecurityScopedResource()
        }
        var fileScoped = false
        var source: URL?
        if folder == nil, let url = Bookmarks.resolve(item.fileBookmark) {
            source = url
            fileScoped = url.startAccessingSecurityScopedResource()
            folder = url.deletingLastPathComponent()
        }
        defer {
            if folderScoped { folder?.stopAccessingSecurityScopedResource() }
            if fileScoped { source?.stopAccessingSecurityScopedResource() }
        }
        guard let folder else {
            items[i].status = .waitingForFolder
            items[i].message = "Its folder can't be reached right now. Trying again every minute."
            save()
            return
        }

        let destination = folder.appendingPathComponent(item.colorizedName)
        let result: Result<Void, Error> = await Task.detached {
            Result { try Self.copy(local, to: destination) }
        }.value

        guard let j = index(id) else { return }
        switch result {
        case .success:
            try? FileManager.default.removeItem(at: local)
            items[j].status = .done
            items[j].localFile = nil
            items[j].savedName = item.colorizedName
            items[j].savedBookmark = Bookmarks.make(destination)
            // REM: His build-9 shakedown — the done row kept "Choose this video's folder…", and after
            // Choose Folder "it just should open the folder with the colorized video".
            items[j].message = nil
            if reveal { self.reveal([id]) }
        case .failure(let error as CopyError) where error == .exists:
            items[j].status = .failed
            items[j].message = "A file named \(item.colorizedName) is already in that folder, so the new copy was kept in the app instead of replacing it."
        case .failure(let error as NSError) where error.domain == NSCocoaErrorDomain
                && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(error.code):
            items[j].status = .needsFolder
            items[j].message = "The app isn't allowed to save in that folder. Choose a folder for the color copy."
        case .failure:
            items[j].status = .waitingForFolder
            items[j].message = "Its folder can't be reached right now. Trying again every minute."
        }
        save()
    }

    /// Opens Finder with these finished copies selected (Mac only).
    private func reveal(_ ids: [UUID]) {
        #if os(macOS)
        let urls = ids.compactMap { item($0)?.savedBookmark }.compactMap { Bookmarks.resolve($0) }
        guard !urls.isEmpty else { return }
        let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        for (url, on) in zip(urls, scoped) where on { url.stopAccessingSecurityScopedResource() }
        #endif
    }

    private enum CopyError: Error { case exists }

    nonisolated private static func copy(_ local: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: [], error: &coordinationError) { url in
            do {
                if FileManager.default.fileExists(atPath: url.path) { throw CopyError.exists }
                try FileManager.default.copyItem(at: local, to: url)
            } catch { thrown = error }
        }
        if let error = coordinationError ?? thrown { throw error }
    }

    private func retrySaving() {
        for item in items where item.status == .waitingForFolder {
            if let i = index(item.id) { items[i].status = .saving }
            Task { await moveIntoPlace(item.id) }
        }
    }

    // MARK: Staying awake through the night

    private func keepAwake(_ on: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = on
        #else
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Colorizing your queue")
        } else if !on, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        #endif
    }

    // MARK: Storage

    private func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }
    private func index(of item: QueueItem) -> Int? { index(item.id) }

    nonisolated static var workFolder: URL {
        let url = URL.applicationSupportDirectory.appendingPathComponent("Working", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var queueFile: URL { URL.applicationSupportDirectory.appendingPathComponent("queue.json") }

    private func load() {
        guard let data = try? Data(contentsOf: Self.queueFile) else { return }
        items = (try? JSONDecoder().decode([QueueItem].self, from: data)) ?? []
    }

    private func save() {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(items).write(to: Self.queueFile, options: .atomic)
    }
}

/// A yes/no that any thread may read and write.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Security-scoped bookmarks — how the app keeps its permission to a file or folder overnight and across launches.
enum Bookmarks {
    static func make(_ url: URL) -> Data? {
        #if os(macOS)
        try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    static func resolve(_ data: Data) -> URL? {
        var stale = false
        #if os(macOS)
        return try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        #else
        return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        #endif
    }
}
