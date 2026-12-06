import Foundation

enum SkinResources {
    static func url(_ name: String, extension ext: String) -> URL? {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Skins")
        }
        // The unbundled SwiftPM executable runs directly from the checkout.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let asset = root.appendingPathComponent("Resources/Skins")
            .appendingPathComponent(name).appendingPathExtension(ext)
        return FileManager.default.fileExists(atPath: asset.path) ? asset : nil
    }
}
