#!/usr/bin/env python3
# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0
"""Run every declared test product from one completed Swift package build."""

import argparse
import json
from pathlib import Path
import re
import subprocess


def products(directory, manifest):
    names = [target["name"] for target in manifest["targets"] if target["type"] == "test"]
    package = manifest["name"]
    if not names or len(names) != len(set(names)) or any(
        re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name) is None for name in [package, *names]
    ):
        raise ValueError("invalid or empty package test inventory")
    aggregate = directory / (package + "PackageTests.xctest")
    split = [directory / (name + ".xctest") for name in sorted(names)]
    if aggregate.exists():
        if any(path.exists() for path in split):
            raise ValueError("ambiguous aggregate and split test products; use a clean build directory")
        selected = [aggregate]
    else:
        selected = split
    executables = [path / "Contents/MacOS" / path.stem for path in selected]
    missing = [str(path) for path in executables if not path.is_file()]
    if missing:
        raise ValueError("missing declared test products: " + ", ".join(missing))
    return executables


def run(executables, arguments, runner, invoke=subprocess.run):
    failure = 0
    for executable in executables:
        print("Swift test product: " + executable.parent.parent.parent.name, flush=True)
        result = invoke([str(runner), str(executable), *arguments], check=False)
        if result.returncode:
            print("✘ Swift test product failed with exit " + str(result.returncode), flush=True)
            if not failure:
                failure = result.returncode if result.returncode > 0 else 128 - result.returncode
    return failure


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list-products", action="store_true")
    parser.add_argument("bin_directory", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("arguments", nargs=argparse.REMAINDER)
    arguments = parser.parse_args()
    if not arguments.bin_directory.is_absolute():
        parser.error("test product directory must be absolute")
    try:
        selected = products(arguments.bin_directory, json.loads(arguments.manifest.read_text()))
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.error(str(error))
    if arguments.list_products:
        for executable in selected:
            print(executable)
        return 0
    return run(selected, arguments.arguments, Path(__file__).with_name("run-swift-testing-bundle.sh"))


if __name__ == "__main__":
    raise SystemExit(main())
