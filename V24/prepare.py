#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Materialize the V24 Metal sources from Silvex 2.4.1's separate engine release."""
import argparse
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tarfile
import tempfile

BASE = Path(__file__).resolve().parent
ENGINE = "1.3-20"
SOURCE = "964c6b3b19af8bea9a016aa1aff6213dcef742de8812af09f191714009776466"
SOURCE_SIZE = 6_129_999
PREFIX = "silvex-engine-" + ENGINE + "/"
sys.dont_write_bytecode = True
sys.path.insert(0, str(BASE / "build"))
import rebuild


def require(ok, why):
    if not ok:
        raise ValueError(why)


def digest(data):
    return sha256(data).hexdigest()


def materialize(archive, check=False, ensure=False):
    require(rebuild.optimized(), "The stock bridge needs no source patch.")
    upstream = BASE.parent / "Silvex/Engine/release.txt"
    release = dict(line.split("=", 1) for line in upstream.read_text().splitlines() if "=" in line)
    require(release.get("version") == ENGINE and release.get("source") == SOURCE,
            "This branch requires the Silvex 2.4.1 release manifest.")
    expected_archive = f"Expected the original engine-{ENGINE}-source.tar.gz release asset."
    require(archive.is_file() and archive.stat().st_size == SOURCE_SIZE, expected_archive)
    # Replay only the bytes we verified, even if another job replaces the files.
    source = archive.read_bytes()
    require(len(source) == SOURCE_SIZE and digest(source) == SOURCE, expected_archive)
    metadata = json.loads((BASE / "patches/manifest.json").read_bytes())
    patch = (BASE / "patches/render.patch").read_bytes()
    require(digest(patch) == metadata["patch"], "Unexpected rendering patch")
    common = {k: v for k, v in json.loads((BASE / "build/winmac-inputs.json").read_bytes()).items()
              if k.startswith("tools/")}
    require(not set(common).intersection(metadata["original"]) and
            metadata["original"].keys() == metadata["sources"].keys(), "Conflicting file lists")
    before = {**common, **metadata["original"]}
    after = {**common, **metadata["sources"]}
    bridge = BASE / "bridge-src"
    final = bridge / "tools"
    require(not bridge.is_symlink() and bridge.is_dir(), "Missing bridge directory")
    if not check and not ensure:
        require(not os.path.lexists(final), "A tools directory already exists. Use --check or a fresh checkout.")
    with tempfile.TemporaryDirectory(prefix=".v24-source-", dir=bridge) as temporary:
        root = Path(temporary)
        with tarfile.open(fileobj=BytesIO(source), mode="r:gz") as engine:
            names = {m.name: m for m in engine.getmembers()}
            for relative, expected in before.items():
                path = PurePosixPath(relative)
                require(relative.startswith("tools/") and ".." not in path.parts and str(path) == relative,
                        "Invalid source path")
                member = names.get(PREFIX + relative)
                if expected is None:
                    require(member is None, "Upstream unexpectedly supplies " + relative)
                    continue
                require(member is not None and member.isfile(), "Missing upstream file " + relative)
                data = engine.extractfile(member).read()
                require(digest(data) == expected, "Changed input " + relative)
                target = root / relative
                target.parent.mkdir(exist_ok=True, parents=True)
                target.write_bytes(data)
                if member.mode & 0o111:
                    target.chmod(0o755)
        # Run outside any enclosing checkout. No script from the archive is executed.
        # --no-index mode is implicit when GIT_CEILING_DIRECTORIES ends discovery.
        env = {"PATH":"/usr/bin:/bin", "GIT_CEILING_DIRECTORIES":str(bridge)}
        for flags in (["--check"], [], ["--reverse", "--check"]):
            subprocess.run(["git","apply","--whitespace=nowarn",*flags],
                           cwd=root, env=env, input=patch, check=True)
        actual = {p.relative_to(root).as_posix():digest(p.read_bytes()) for p in root.rglob("*") if p.is_file()}
        require(actual == after, "Patched source set differs from the reviewed files")
        if ensure and os.path.lexists(final):
            require(final.is_dir() and not final.is_symlink(), "Redirected bridge inputs")
            files = list(final.rglob("*"))
            require(all(not p.is_symlink() and (p.is_dir() or p.is_file()) for p in files),
                    "Unexpected entry in prepared bridge inputs")
            existing = {p.relative_to(bridge).as_posix(): digest(p.read_bytes())
                        for p in files if p.is_file()}
            require(existing == after, "Existing bridge sources differ. Use a fresh checkout.")
        elif not check:
            require(not os.path.lexists(final), "The destination is in use.")
            (root / "tools").rename(final)
    print(f"Silvex {ENGINE} verified. {len(after)} bridge inputs, {len(metadata['sources'])} changes.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="Replay and verify without keeping sources")
    mode.add_argument("--ensure", action="store_true", help="Prepare if absent or verify an existing checkout")
    args = parser.parse_args()
    materialize(args.source, args.check, args.ensure)
