__copyright__ = "Copyright © 2026 王孝慈. All rights reserved."

from pathlib import Path
import argparse
import json
import os
import platform
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True


def native_capture(project, wallpaper, production=False):
    root = Path(tempfile.mkdtemp(prefix="mirage-native-color-diagnostics-"))
    (root / "runtime.json").write_text(json.dumps(dict(speed=1, scriptStorage={})))
    print(f"Native capture output: {root}", flush=True)
    variants = [("vulkan", False), ("vulkan", True), ("metal", False), ("metal", True)] if production else [("vulkan", False), ("metal", False), ("optimized", False), ("precise_math", False), ("metal", True)]
    for variant, metalfx in variants:
        name = variant + ("-metalfx" if metalfx else "")
        out = root / name
        out.mkdir()
        cache = root / (name + "-cache")
        cache.mkdir()
        env = {k: v for k, v in os.environ.items() if not k.startswith("SCENERENDERER_")}
        env.update(RSTD_LOG="info", SCENERENDERER_DIAGNOSTICS_DIR=str(out))
        if variant == "optimized":
            env["SCENERENDERER_OPTIMIZE_COPIES"] = "1"
        if variant == "precise_math":
            env["SCENERENDERER_PRECISE_MATH"] = "1"
        preset = "macos-arm64-clang-release" if platform.machine() == "arm64" else "macos-clang-release"
        backend = "vulkan" if variant == "vulkan" else "metal"
        executable = "SceneWallpaper" if backend == "vulkan" else "SceneWallpaperMetal"
        build = Path(os.environ.get("MIRAGE_SCENE_BUILD_DIR", project.parent / "SceneRenderer/build" / preset))
        command = [str(build / "Tools/SceneWallpaper" / executable),
                   str(project.parent / "assets"), str(wallpaper.resolve()), "--fps", "30", "--resolution", "800x520",
                   "--muted", "--external-spectrum", "--runtime", str(root / "runtime.json"), "--cache-path", str(cache), "--run-seconds", "110"]
        if metalfx:
            command.append("--metalfx")
        with (out / "renderer.log").open("w") as log:
            process = subprocess.Popen(command, env=env, cwd=cache, stdout=log, stderr=subprocess.STDOUT)
            try:
                deadline = time.monotonic() + 120
                while process.poll() is None and time.monotonic() < deadline and not (out / "ready").exists():
                    time.sleep(0.2)
                assert (out / "ready").exists(), f"Renderer did not become ready: {out}"
                assert not (out / "frame.ppm").exists(), "Readback ran before live observation"
                assert not list(out.glob("stage-*.ppm")), "Stage readback ran before live observation"
                (out / "capture").write_bytes(b"")
                deadline = time.monotonic() + 20
                while process.poll() is None and time.monotonic() < deadline:
                    if (out / "captured").exists():
                        break
                    time.sleep(0.1)
                assert (out / "captured").exists(), f"Capture incomplete: {out}"
                assert (out / "frame.ppm").stat().st_size > 1000
                mode = json.loads((out / "presentation.json").read_text())
                assert mode["backend"] == backend and mode["metalfx_requested"] == metalfx
                assert (out / "present.ppm").stat().st_size > 1000
                for stage in out.glob("stage-*.json"):
                    assert stage.with_suffix(".ppm").stat().st_size > 10
                    assert len(json.loads(stage.read_text())["channels"]) == 4
                print(f"{name}: live observation precedes capture; stages and final output recorded; {mode}", flush=True)
            finally:
                if process.poll() is None:
                    process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--native", action="store_true")
    parser.add_argument("--production", action="store_true")
    parser.add_argument("--wallpaper", type=Path)
    args = parser.parse_args()
    if args.native and args.wallpaper is None:
        parser.error("--native requires --wallpaper")
    project = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run([sys.executable, project / "scripts/build_scene_diagnostics.py", "--output", tmp], check=True)
        payload = json.loads((Path(tmp) / "manifest.json").read_text())
        assert payload["schema"] == 3 and payload["backends"] == ["vulkan", "metal"]
    for language in ("en", "zh-Hans", "zh-Hant"):
        path = project / f"Mirage Wallpaper/Resources/{language}.lproj/Localizable.strings"
        parsed = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)]))
        assert "场景颜色诊断" in parsed
        assert "诊断：原生 Metal" in parsed
        assert "导出诊断报告…" in parsed
    with tempfile.TemporaryDirectory(prefix="mirage-diagnostics-tests-") as temporary:
        binary = Path(temporary) / "SceneDiagnosticsRegression"
        subprocess.run([
            "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-target", f"{platform.machine()}-apple-macos14.2",
            str(project / "WallpaperLayout/SceneBackend.swift"),
            str(project / "Mirage Wallpaper/Services/SceneColorDiagnostics.swift"),
            str(project / "Tests/SceneDiagnosticRegression.swift"), "-o", str(binary),
        ], check=True, timeout=180)
        subprocess.run([str(binary)], check=True, timeout=45)
    print("Vulkan and Metal configuration and three localization catalogs passed", flush=True)
    if args.native:
        native_capture(project, args.wallpaper, args.production)


if __name__ == "__main__":
    main()
