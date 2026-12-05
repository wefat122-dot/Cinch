import Foundation

/// UserDefaults keys shared by the main window (`MainViewModel`) and the Settings window.
enum AppSettings {
    static let tierKey = "encoderTier"
    static let targetSizeGBKey = "targetSizeGB"
    /// Empty string means "next to the source file".
    static let outputDirectoryKey = "outputDirectoryPath"
    static let notifyKey = "notifyOnFinish"

    static var outputDirectory: URL? {
        guard let path = UserDefaults.standard.string(forKey: outputDirectoryKey), !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static var notifyOnFinish: Bool {
        UserDefaults.standard.object(forKey: notifyKey) as? Bool ?? true
    }
}
