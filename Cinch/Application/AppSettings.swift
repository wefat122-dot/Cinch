import Foundation
import SwiftUI

/// Persistent user preferences backed by UserDefaults via @AppStorage.
@MainActor
final class AppSettings: ObservableObject {
    @AppStorage("defaultTier") var defaultTier: EncoderTier.RawValue = EncoderTier.fast.rawValue
    @AppStorage("defaultTargetSizeMB") var defaultTargetSizeMB: Int = 5000
    @AppStorage("outputDirectory") var outputDirectoryPath: String = ""
    @AppStorage("outputNameTemplate") var outputNameTemplate: String = "{name}.transcoded"
    @AppStorage("preAnalysisDepth") var preAnalysisDepth: String = "medium"

    static let shared = AppSettings()
}

enum PreAnalysisDepth: String, CaseIterable, Identifiable, Sendable {
    case fast
    case medium
    case deep

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .fast:   "快"
        case .medium: "中"
        case .deep:   "深"
        }
    }
}
