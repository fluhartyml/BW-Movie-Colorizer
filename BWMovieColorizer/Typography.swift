//
//  Typography.swift
//  BWMovieColorizer
//
// REM  HIS RULE: app text is 18 pt at the smallest, set as sizes — not .body / .caption, which the system can make
// REM  smaller (feedback_18pt_minimum_font).
//

import SwiftUI

extension Font {
    static let appBody = Font.system(size: 20)
    static let appDetail = Font.system(size: 18)
    static let appHeadline = Font.system(size: 22, weight: .semibold)
    static let appTitle = Font.system(size: 30, weight: .semibold)
    static let appPercent = Font.system(size: 34, weight: .semibold).monospacedDigit()
}
