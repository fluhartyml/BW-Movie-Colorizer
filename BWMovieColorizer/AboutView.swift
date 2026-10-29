//
//  AboutView.swift
//  BWMovieColorizer
//
//  About — the exact build, contact links, credits for DDColor, and the copyright line with the no-ownership disclaimer.
//
// REM  His standing rule (every_app_credits_others_code_and_disclaims_ownership): every app's About and README name each
// REM  third-party work with its author and license, plus a line that his copyright claims none of it. DDColor is
// REM  Apache-2.0, so its license text ships in the app (DDColor-LICENSE.txt) and is shown here in full.
// REM  B&W Movie Colorizer has no support page of its own yet, so the support INDEX is used — not an invented address.
//

import SwiftUI

enum Links {
    static let portfolio = URL(string: "https://fluharty.me")!
    static let support = URL(string: "https://fluharty.me/support/")!
    static let privacy = URL(string: "https://fluharty.me/privacy")!
    static let ddcolor = URL(string: "https://github.com/piddnad/DDColor")!
    static let videoColorizer = URL(string: "https://github.com/fluhartyml/video-colorizer")!
}

struct AboutView: View {
    @State private var showLicense = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    Image(systemName: "paintpalette.fill").font(.system(size: 56)).foregroundStyle(.tint)
                    Text("B&W Movie Colorizer").font(.appTitle)
                }
                Text(BuildStamp.summary).textSelection(.enabled)
                Text("Colorizes your black-and-white movies on this device and saves a color copy of each in the folder you choose. Nothing leaves your device.")
                    .foregroundStyle(.secondary)

                section("Contact & Feedback")
                link("Michael Fluharty", Links.portfolio)
                link("Support & feedback", Links.support)
                link("Privacy", Links.privacy)

                section("Built on")
                Text("DDColor — the colorizing model and its trained weights — by Xiaoyang Kang, Tao Yang, Wenqi Ouyang, Peiran Ren, Lingzhi Li and Xuansong Xie (ICCV 2023), Apache License 2.0. Converted to Core ML for this app.")
                link("DDColor", Links.ddcolor)
                Button(showLicense ? "Hide the DDColor License" : "Show the DDColor License") { showLicense.toggle() }
                if showLicense {
                    Text(Self.licenseText).font(.system(size: 18).monospaced()).textSelection(.enabled)
                }
                Text("video-colorizer (MIT) — the open-source scripts this app's colorizing follows: the Core ML conversion, the color steadying across frames, and the measurements behind them.")
                link("video-colorizer", Links.videoColorizer)

                section("Copyright")
                Text("Copyright © 2026 Michael Fluharty. Engineered with Claude. This copyright covers Michael Fluharty's original work only. It does not claim or intend ownership of the work of the original developers named here. DDColor and its weights belong to their authors.")
                    .foregroundStyle(.secondary)
            }
            .font(.appBody)
            .fixedSize(horizontal: false, vertical: true)
            .padding(32)
        }
        .frame(minWidth: 520, minHeight: 420)
    }

    private static let licenseText: String = {
        guard let url = Bundle.main.url(forResource: "DDColor-LICENSE", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "Apache License 2.0 — apache.org/licenses/LICENSE-2.0" }
        return text
    }()

    private func section(_ title: String) -> some View {
        Text(title).font(.appHeadline).padding(.top, 6)
    }

    private func link(_ title: String, _ url: URL) -> some View {
        HStack(spacing: 8) {
            Text("\(title):")
            Link(url.absoluteString.replacingOccurrences(of: "https://", with: ""), destination: url)
        }
    }
}

#Preview {
    AboutView()
}
