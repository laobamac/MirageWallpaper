//
//  Mirage Wallpaper
//

import Foundation

@main
struct DesktopWallpaperStoreRegression {
    typealias Slot = [String: Any]

    static func encode(_ value: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    static func image(_ url: URL) throws -> Slot {
        let configuration: Slot = ["type": "imageFile", "url": ["relative": url.absoluteString]]
        let choice: Slot = ["Provider": "com.apple.wallpaper.choice.image",
                            "Configuration": try encode(configuration)]
        return ["Type": "individual", "Desktop": ["Content": ["Choices": [choice]]]]
    }

    static func main() throws {
        let first = URL(fileURLWithPath: "/wallpaper1.heic")
        let second = URL(fileURLWithPath: "/wallpaper2.heic")
        let old = try image(first)
        let current = try image(second)
        let idle: Slot = ["Type": "idle", "Idle": ["Content": Slot()]]
        var failures = [String]()

        func check(_ name: String, shared: Slot, space: String?, expected: URL?,
                   other: Slot? = nil) throws {
            let root: Slot = [
                "AllSpacesAndDisplays": shared,
                "Spaces": [
                    "desktop": ["Displays": ["D": current]],
                    "fullscreen": ["Displays": ["D": other ?? old]]
                ]
            ]
            guard let store = DesktopWallpaperStore(data: try encode(root)) else {
                fatalError("Invalid fixture: \(name)")
            }
            if store.picture(for: "D", in: space)?.url != expected ||
                store.matches(first, for: "D", in: space) != (expected == first) ||
                store.matches(second, for: "D", in: space) != (expected == second) {
                failures.append(name)
            }
        }

        try check("current Space", shared: idle, space: "desktop", expected: second)
        try check("fullscreen Space", shared: idle, space: "fullscreen", expected: first)
        try check("unknown Space, different images", shared: idle, space: nil, expected: nil)
        try check("unknown Space, same image", shared: idle, space: nil, expected: second, other: current)
        try check("shared desktop wins", shared: old, space: "desktop", expected: first)
        try check("missing Idle", shared: ["Type": "idle"], space: "desktop", expected: nil)
        try check("missing Desktop", shared: ["Type": "individual"], space: "desktop", expected: nil)
        var withDesktop = idle
        withDesktop["Desktop"] = old["Desktop"]
        try check("explicit desktop wins", shared: withDesktop, space: "desktop", expected: first)
        withDesktop["Desktop"] = ["Content": ["Choices": [["Provider": "unknown"]]]]
        try check("unsupported desktop blocks fallback", shared: withDesktop, space: "desktop", expected: nil)

        guard failures.isEmpty else {
            print("DesktopWallpaperStoreRegression failed: \(failures.joined(separator: ", "))")
            exit(1)
        }
        print("DesktopWallpaperStoreRegression: ok")
    }
}
