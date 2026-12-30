#!/usr/bin/env python3
"""Build the optional offline Rust archives for a release from a Mac or Linux."""
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "macos" / "prebuilt"
TARGETS = {"arm64": "aarch64-apple-darwin", "x86_64": "x86_64-apple-darwin"}
ENV = dict(os.environ, MACOSX_DEPLOYMENT_TARGET="13.0")
CACHE = Path(ENV.get("CARGO_TARGET_DIR", ROOT / "target")).expanduser()
LIB = "libjustnow_core.a"


def run(*args):
    return subprocess.check_output(args, cwd=ROOT, env=ENV, text=True).strip()


def licenses():
    # Use the exact dependency graph for the core, not the Windows workspace.
    chosen = set(run("cargo", "tree", "--locked", "--no-dedupe", "-p", "justnow-core",
                     "--features", "ffi", "--target", TARGETS["arm64"], "--prefix", "none",
                     "--format", "{p}").splitlines())
    meta = json.loads(run("cargo", "metadata", "--locked", "--format-version", "1",
                          "--filter-platform", TARGETS["arm64"]))
    docs = Path(run("rustc", "--print", "sysroot")) / "share" / "doc" / "rust"
    notices = ["JustNow / Third-party notices", run("rustc", "--version"),
               "Rust standard library (MIT). See also https://doc.rust-lang.org/std/"]
    notices.append((docs / "licenses" / "MIT.txt").read_text(encoding="utf-8"))
    annotated = set()
    for package in meta["packages"]:
        tag = package["name"] + " v" + package["version"]
        if tag not in chosen or not package["source"]:
            continue
        directory = Path(package["manifest_path"]).parent
        path = next(directory / name for name in ("LICENSE-MIT", "LICENSE-MIT.md", "LICENSE.md")
                    if (directory / name).is_file())
        notices.extend([tag, path.read_text(encoding="utf-8")])
        annotated.add(tag)
    unlisted = {p for p in chosen - annotated if not p.startswith("justnow-core v")}
    if unlisted:
        raise SystemExit("Check dependency licenses: " + str(unlisted))
    (OUTPUT / "NOTICE.txt").write_bytes(("\n\n".join(notices) + "\n").encode())
    shutil.copyfile(docs / "COPYRIGHT-library.html", OUTPUT / "Rust-licenses.html")


def main():
    os.chdir(ROOT)
    OUTPUT.mkdir(exist_ok=True)
    flags = [f"--remap-path-prefix={Path.home()}=/build",
             f"--remap-path-prefix={ROOT}=/build/JustNow"]
    ENV["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join(flags)
    args = ["cargo", "build", "--release", "--locked", "-p", "justnow-core", "--features", "ffi"]
    for triple in TARGETS.values():
        args.extend(["--target", triple])
    subprocess.run(args, check=True, env=ENV)
    paths = []
    for arch, triple in TARGETS.items():
        path = OUTPUT / arch / LIB
        path.parent.mkdir(exist_ok=True)
        shutil.copyfile(CACHE / triple / "release" / LIB, path)
        paths.append(path)
    licenses()
    paths.extend([OUTPUT / "NOTICE.txt", OUTPUT / "Rust-licenses.html",
                  ROOT / "Cargo.lock", ROOT / "Cargo.toml", ROOT / "crates/justnow-core/Cargo.toml"])
    paths.extend(sorted((ROOT / "crates/justnow-core/src").glob("*.rs")))
    paths.extend(sorted((ROOT / "crates/justnow-core/include").glob("*")))
    lines = [f"{sha256(p.read_bytes()).hexdigest()}  {p.relative_to(ROOT).as_posix()}\n" for p in paths]
    (OUTPUT / "SHA256SUMS").write_bytes("".join(lines).encode())
    print(f"Prepared {OUTPUT}")


if __name__ == "__main__":
    main()
