import Foundation
import Darwin

private let copyrightNotice = "Copyright © 2026 王孝慈. All rights reserved."

@main
struct SharedRuntimeSandboxProbe {
    static func main() throws {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let assets = contents.appendingPathComponent("Resources/assets")
        let names = try FileManager.default.contentsOfDirectory(atPath: assets.path)
        guard !names.isEmpty else { throw NSError(domain: "EmptyAssets", code: 1) }
        let manifest = try Data(contentsOf: contents.appendingPathComponent("Resources/scene-runtime.json"))
        let runtime = try JSONSerialization.jsonObject(with: manifest) as? [String: Any]
        guard runtime?["abi"] as? Int == 2, runtime?["backend"] as? String == "vulkan",
              runtime?["backends"] as? [String] == ["vulkan", "metal"] else {
            throw NSError(domain: "InvalidSceneRuntime", code: 5)
        }
        var handles: [UnsafeMutableRawPointer] = []
        defer { handles.forEach { dlclose($0) } }
        for name in ["libMirageSceneMetal.dylib", "libMirageSceneSaver.dylib"] {
            let lib = contents.appendingPathComponent("Frameworks/\(name)")
            guard let handle = dlopen(lib.path, RTLD_NOW | RTLD_LOCAL) else {
                throw NSError(domain: String(cString: dlerror()), code: 2)
            }
            handles.append(handle)
            guard dlsym(handle, "MirageSceneDesktopCreateWithRuntime") != nil else {
                throw NSError(domain: "MissingNativeEntryPoint", code: 3)
            }
        }
        guard getenv("APP_SANDBOX_CONTAINER_ID") != nil else {
            throw NSError(domain: "SandboxNotActive", code: 4)
        }
        print("PASS: App Sandbox active; shared extension assets, Vulkan and Metal runtimes accessible")
    }
}
