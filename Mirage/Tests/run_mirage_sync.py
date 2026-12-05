#!/usr/bin/env python3
#
#  Mirage Wallpaper
#
#  Copyright © 2026 王孝慈. All rights reserved.
#

from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
services = root / "Mirage/Mirage Wallpaper/Services"

sources = [
    services / "PathContainment.swift",
    services / "MobileSocketIO.swift",
    services / "MirageSyncProtocol.swift",
    services / "MirageSyncCrypto.swift",
    services / "MirageSyncSPAKE2.swift",
    services / "MirageSyncTrustStore.swift",
    services / "MirageSyncResumeStore.swift",
    services / "MirageSyncTransport.swift",
    services / "MirageSyncHandshake.swift",
    services / "MirageSyncManifestBuilder.swift",
    services / "MirageSyncTransferEngine.swift",
    services / "MirageSyncConnection.swift",
    services / "MirageSyncLibraryIngestor.swift",
    root / "Mirage/Tests/MirageSyncRegression.swift",
]

with tempfile.TemporaryDirectory(prefix="mirage-sync-tests-") as temp:
    directory = Path(temp)
    shim = directory / "LShim.swift"
    shim.write_text(
        "import Foundation\n"
        "func L(_ key: String, _ arguments: CVarArg...) -> String { key }\n",
        encoding="utf-8",
    )
    # Verify MirageSyncProtocol typechecks standalone with Foundation alone.
    subprocess.run(
        [
            "swiftc",
            "-typecheck",
            "-parse-as-library",
            "-strict-concurrency=complete",
            "-warnings-as-errors",
            str(services / "MirageSyncProtocol.swift"),
            str(shim),
        ],
        check=True,
    )

    executable = directory / "mirage_sync_regression"
    subprocess.run(
        [
            "swiftc",
            "-strict-concurrency=complete",
            "-warnings-as-errors",
            *[str(src) for src in sources],
            "-o",
            str(executable),
        ],
        check=True,
    )
    subprocess.run([str(executable)], check=True)
