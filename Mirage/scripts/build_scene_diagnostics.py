__copyright__ = "Copyright © 2026 王孝慈. All rights reserved."

import argparse
import json
from pathlib import Path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    directory = parser.parse_args().output
    directory.mkdir(parents=True, exist_ok=True)
    manifest = dict(schema=3, backends=["vulkan", "metal"], language="MSL 3.1",
                    options=["optimize_copies", "precise_math", "metalfx"])
    (directory / "manifest.json").write_text(json.dumps(manifest, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
