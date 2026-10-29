//
//  ColorAdjustView.swift
//  BWMovieColorizer
//
//  Three sample frames of one movie and the sliders that set its color: Color strength, Contrast, Brightness.
//
// REM  HIS DESIGN, 2026-10-28 ("yes build it"): when a movie is added, the app picks 3 frames spread through it (skipping
// REM  title cards) and shows them above three sliders. Each slider rests in the middle and has a reset. The settings are
// REM  saved with that movie and used for the whole run.
// REM  · Opens by itself when ONE movie is added; a folder of many doesn't open a sheet per movie — each row has
// REM    "Adjust Color…" instead.
// REM  · Sliders: rest value in the centre, even marks both ways, no snapping, no decimals shown
// REM    (feedback_label_numbers_people_can_see_not_compute).
// REM  · Once the movie starts, its color is fixed (like Reframe), so the row's button goes away.
// REM  · The sample frames are colored by a second copy of the model, so this works while another movie is colorizing;
// REM    that movie slows for the few seconds the samples take.
//

import SwiftUI

struct ColorAdjustView: View {
    @Environment(QueueStore.self) private var queue
    @Environment(\.dismiss) private var dismiss
    let itemID: UUID

    @State private var adjust = ColorAdjustments.normal
    @State private var samples: [ColorSample] = []
    @State private var images: [CGImage] = []
    @State private var failure: String?
    @State private var loaded = false

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 28) {
                    if let name = queue.item(itemID)?.name {
                        Text(name).font(.appHeadline).multilineTextAlignment(.center)
                    }
                    pictures(wide: geo.size.width >= 700)
                    // REM: His preset, 2026-10-29 ("yes make it a preset"): one click sets the look; the sliders still fine-tune.
                    Button {
                        adjust = adjust.isGolden ? .normal : .goldenCinemaAge
                    } label: {
                        Label("Golden Cinema Age", systemImage: adjust.isGolden ? "checkmark.circle.fill" : "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(adjust.isGolden ? .orange : .accentColor)
                    .font(.appHeadline)
                    .help("Rich color and deep contrast, in the style of 1930s and 1940s color films. Click again to go back to Normal.")
                    VStack(spacing: 24) {
                        AdjustSlider(title: "Color strength", less: "Grayer", more: "Bolder", value: $adjust.strength)
                        AdjustSlider(title: "Contrast", less: "Softer", more: "Punchier", value: $adjust.contrast)
                        AdjustSlider(title: "Brightness", less: "Darker", more: "Brighter", value: $adjust.brightness)
                    }
                    .frame(maxWidth: 640)
                    Button("Reset All") { adjust = .normal }
                        .buttonStyle(.bordered)
                        .font(.appHeadline)
                        .disabled(adjust.isNormal)
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
        }
        .font(.appBody)
        .navigationTitle("Adjust Color")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        #if os(macOS)
        .frame(minWidth: 760, minHeight: 720)
        #endif
        .onAppear { adjust = queue.item(itemID)?.colors ?? .normal }
        .task { await loadSamples() }
        // Each move of a slider repaints the samples; a newer move cancels the repaint still running.
        .task(id: adjust) {
            queue.setColors(adjust, for: itemID)
            guard loaded else { return }
            let samples = samples, adjust = adjust
            let painted = await Task.detached(priority: .userInitiated) { ColorSamples.render(samples, adjust) }.value
            if !Task.isCancelled { images = painted }
        }
    }

    @ViewBuilder
    private func pictures(wide: Bool) -> some View {
        if let failure {
            Text("The sample frames couldn't be made: \(failure)").foregroundStyle(.secondary)
        } else if images.isEmpty {
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text("Coloring three sample frames…").foregroundStyle(.secondary)
            }
            .frame(height: wide ? 220 : 300)
        } else {
            let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
            layout {
                ForEach(images.indices, id: \.self) { i in
                    Image(decorative: images[i], scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func loadSamples() async {
        guard let item = queue.item(itemID), let url = Bookmarks.resolve(item.fileBookmark) else {
            failure = "the video can't be reached. Is its drive connected?"
            return
        }
        let adjust = adjust
        let result: Result<([ColorSample], [CGImage]), Error> = await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let samples = try await ColorSamples.load(url, colorizer: try Colorizer())
                return .success((samples, ColorSamples.render(samples, adjust)))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let (made, painted)):
            samples = made
            // A slider moved while the samples were being made: paint them as the sliders are now.
            images = adjust == self.adjust ? painted : ColorSamples.render(made, self.adjust)
            loaded = true
        case .failure(let error):
            failure = error.localizedDescription
        }
    }
}

/// A slider that rests in the middle, with even marks both ways and a reset.
private struct AdjustSlider: View {
    let title: String
    let less: String
    let more: String
    @Binding var value: Double

    /// Marks at every quarter of the way to each end.
    private static let marks = 9
    /// About half the slider knob's width — where the track's ends really are.
    private static let inset: CGFloat = 11

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.appHeadline)
                Spacer()
                Button("Reset") { value = 0 }
                    .font(.appDetail)
                    .disabled(value == 0)
            }
            Slider(value: $value, in: -1...1)
                .accessibilityLabel(title)
                .accessibilityValue(value == 0 ? "Normal" : value < 0 ? less : more)
            HStack(spacing: 0) {
                ForEach(0..<Self.marks, id: \.self) { i in
                    Capsule()
                        .fill(i == Self.marks / 2 ? Color.primary : Color.secondary)
                        .frame(width: 2, height: i == Self.marks / 2 ? 12 : 7)
                    if i < Self.marks - 1 { Spacer(minLength: 0) }
                }
            }
            .padding(.horizontal, Self.inset)
            .accessibilityHidden(true)
            ZStack {
                Text("Normal").frame(maxWidth: .infinity, alignment: .center)
                HStack {
                    Text(less)
                    Spacer()
                    Text(more)
                }
            }
            .font(.appDetail)
            .foregroundStyle(.secondary)
        }
    }
}
