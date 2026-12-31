private let sceneDiagnosticRegressionCopyright = "Copyright © 2026 王孝慈. All rights reserved."

import Foundation

func L(_ key: String) -> String { key }

@main
struct SceneDiagnosticRegression {
    @MainActor
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ name: String) {
            precondition(value(), name)
            checks += 1
        }
        let defaults = SceneDiagnosticCase.plan(metalFX: false)
        check(defaults.map(\.id) == ["A", "B", "C", "D"], "case order")
        check(defaults[3].status == "skipped", "skip redundant MetalFX")
        let enabled = SceneDiagnosticCase.plan(metalFX: true)
        check(enabled.allSatisfy { $0.status == "pending" }, "enabled comparisons")
        check(enabled[1].optimizeCopies && !enabled[1].preciseMath && enabled[1].metalFX, "isolated copy optimization")
        check(!enabled[2].optimizeCopies && enabled[2].preciseMath && enabled[2].metalFX, "isolated precise math")
        check(!enabled[3].optimizeCopies && !enabled[3].preciseMath && !enabled[3].metalFX, "isolated MetalFX")
        var results = defaults
        for index in 0...2 { results[index].status = "completed"; results[index].observation = index == 1 ? "normal" : "green" }
        check(SceneDiagnosticCase.conclusion(results) == "copy_texture_optimization_requires_analysis", "texture optimization")
        results[1].status = "failed"
        check(SceneDiagnosticCase.conclusion(results) == "stage_data_requires_analysis", "failed captures are excluded")
        results[0].observation = "normal"
        check(SceneDiagnosticCase.conclusion(results) == "baseline_not_reproduced_or_unconfirmed", "require baseline reproduction")
        results[0].observation = "green"
        results[0].status = "failed"
        check(SceneDiagnosticCase.conclusion(results) == "baseline_not_reproduced_or_unconfirmed", "never accept failed baseline")
        let redacted = SceneColorDiagnostics.sanitized("/Users/test/private token=secret password=hidden https://host/?key=hidden", home: "/Users/test")
        check(!redacted.contains("secret") && !redacted.contains("hidden") && !redacted.contains("/Users/test"), "log redaction")
        let properties = SceneColorDiagnostics.redactedProperties(["rgb": false, "color": "1 0.5 0", "text": "private text", "file": ["type": "scenetexture", "value": "/Users/test/photo.png"]]) as! [String: Any]
        check(properties["text"] as? String == "<REDACTED>", "redact custom text")
        check(properties["color"] as? String == "1 0.5 0", "preserve diagnostic color")
        check((properties["file"] as? [String: String])?["value"] == "<REDACTED>", "redact custom files")
        let root = FileManager.default.temporaryDirectory.appending(path: "scene-diagnostic-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        for directory in ["frameworks", "payload", "assets"] {
            try FileManager.default.createDirectory(at: root.appending(path: directory), withIntermediateDirectories: true)
        }
        for file in ["frameworks/libMirageSceneMetal.dylib", "scene.pkg"] {
            try Data("fixture".utf8).write(to: root.appending(path: file))
        }
        try Data("{\"schema\":3,\"backends\":[\"vulkan\",\"metal\"]}".utf8).write(to: root.appending(path: "payload/manifest.json"))
        let executable = root.appending(path: "renderer")
        try "#!/bin/sh\nprintf 'token=secret\\n'\nprintf ready > \"$SCENERENDERER_DIAGNOSTICS_DIR/ready\"\nfor file in frame.ppm present.ppm presentation.json; do printf data > \"$SCENERENDERER_DIAGNOSTICS_DIR/$file\"; done\nprintf captured > \"$SCENERENDERER_DIAGNOSTICS_DIR/captured\"\nexec /bin/sleep 30\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let request = SceneDiagnosticRequest(package: root.appending(path: "scene.pkg"), assets: root.appending(path: "assets"), renderer: executable, backend: .metal,
            frameworks: root.appending(path: "frameworks"), payload: root.appending(path: "payload"), properties: Data("{\"rgb\":false}".utf8),
            runtime: Data("{\"speed\":1,\"scriptStorage\":{\"private\":\"secret\"}}".utf8), arguments: [], metadata: [:], metalFX: false)
        let runner = SceneColorDiagnostics(request: request)
        runner.start()
        for _ in 0..<300 {
            if runner.ready {
                runner.observe(runner.cases.first(where: { $0.status == "running" })?.id == "B" ? "normal" : "green")
            }
            if runner.finished { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        check(runner.finished && !runner.running, "process orchestration finishes")
        check(runner.cases.filter { $0.status == "completed" }.count == 3, "run nonredundant cases")
        check(SceneDiagnosticCase.conclusion(runner.cases) == "copy_texture_optimization_requires_analysis", "orchestration attribution")
        let report = runner.reportURL!
        let reportText = try String(contentsOf: report.appending(path: "report.json"), encoding: .utf8)
        check(!reportText.contains("secret"), "exclude script storage")
        let log = try String(contentsOf: report.appending(path: "A/renderer.log"), encoding: .utf8)
        check(!log.contains("secret") && log.contains("REDACTED"), "export only redacted logs")
        let archive = root.appending(path: "report.zip")
        try await runner.archiveReport(to: archive)
        let listing = Process()
        let listingPipe = Pipe()
        listing.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        listing.arguments = ["-Z1", archive.path]
        listing.standardOutput = listingPipe
        try listing.run()
        let entries = String(decoding: listingPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        listing.waitUntilExit()
        check(listing.terminationStatus == 0 && entries.contains("Report/report.json"), "valid exported archive")
        check(!entries.contains("cache-") && !entries.contains("runtime.json") && !entries.contains("properties.json"), "archive excludes private inputs")
        runner.cleanup()
        check(!FileManager.default.fileExists(atPath: report.path), "session cleanup")
        let noRepro = SceneColorDiagnostics(request: request)
        noRepro.start()
        for _ in 0..<200 {
            if noRepro.ready { noRepro.observe("normal") }
            if noRepro.finished { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        check(noRepro.finished && noRepro.cases[1].reason == "baseline_not_reproduced_or_unconfirmed", "stop unnecessary comparisons")
        noRepro.cleanup()
        let cancel = SceneColorDiagnostics(request: request)
        cancel.start()
        for _ in 0..<100 {
            if cancel.ready { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        cancel.cancel()
        for _ in 0..<100 {
            if cancel.finished { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        check(cancel.finished && !cancel.running, "cancellation reaps child")
        cancel.cleanup()
        print("Scene diagnostics: \(checks) checks passed")
    }
}
