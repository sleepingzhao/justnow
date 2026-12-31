#!/usr/bin/env python3
"""Package x64 Windows builds with notices from the locked build graph."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def notices(directory):
    # Keep the exact source notices, including nested licenses such as Unicode.
    for path in sorted(directory.rglob("*")):
        if not path.is_file() or path.is_symlink():
            continue
        parts = path.relative_to(directory).parts
        name = path.name.lower()
        if (
            name.startswith(("license", "licence", "copying", "copyright", "notice", "unlicense"))
            or any(p.lower() in ("license", "licenses", "licences") for p in parts[:-1])
        ) and path.suffix.lower() in ("", ".txt", ".md", ".rst", ".html", ".pdf"):
            yield path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--llvm-mingw", type=Path, help="LLVM MinGW root for local test builds")
    llvm = parser.parse_args().llvm_mingw
    triple = "x86_64-pc-windows-gnullvm" if llvm else "x86_64-pc-windows-msvc"
    meta = json.loads(run("cargo", "metadata", "--locked", "--format-version=1", "--filter-platform", triple))
    root = next(p for p in meta["packages"] if p["name"] == "justnow" and not p["source"])
    version = root["version"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-test\.[0-9]+)?", version):
        raise ValueError("Expected a release or numbered test version")
    if llvm and "-test." not in version:
        raise ValueError("Use the MSVC workflow for releases")
    exe = Path(meta["target_directory"]) / triple / "release" / "justnow.exe"
    rust_version = run("rustc", "--version")
    prefix = f"JustNow-Windows-x64-{version}"
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    output = dist / (prefix + ".zip")
    temporary = output.with_suffix(".zip.tmp")
    contents = {"JustNow.exe": exe, "LICENSE": ROOT / "LICENSE"}
    if llvm:
        contents["licenses/llvm/LICENSE.TXT"] = llvm / "LICENSE.TXT"
        notices_dir = llvm / "x86_64-w64-mingw32" / "share" / "mingw32"
        for name in ("COPYING", "COPYING.MinGW-w64.txt", "COPYING.MinGW-w64-runtime.txt", "COPYING.winpthreads.txt"):
            contents["licenses/mingw/" + name] = notices_dir / name
    docs = Path(run("rustc", "--print", "sysroot")) / "share" / "doc" / "rust"
    for name in ("core-dependencies.txt", "Rust-licenses.html", "README.md"):
        contents["licenses/source-notices/" + name] = ROOT / "licenses" / name
    std_notice = docs / "COPYRIGHT-library.html"
    if not std_notice.is_file():
        raise RuntimeError("Missing Rust standard-library notices in toolchain; install the rust-docs component")
    contents["licenses/rust-standard-library.html"] = std_notice
    contents["README-Windows.txt"] = ROOT / "scripts" / "README-Windows.txt"
    catalog = ["JustNow build notices", rust_version, "", "Locked dependencies for the Windows target:"]
    for p in sorted(meta["packages"], key=lambda v: (v["name"], v["version"])):
        if not p["source"]:
            continue
        directory = Path(p["manifest_path"]).parent
        chosen = list(notices(directory))
        if p.get("license_file"):
            extra = (directory/p["license_file"]).resolve()
            if not extra.is_relative_to(directory.resolve()) or not extra.is_file():
                raise RuntimeError(f"Invalid license file: {p['name']}")
            if extra not in chosen:
                chosen.append(extra)
        if not chosen:
            raise RuntimeError(f"Missing third-party license: {p['name']} {p['version']}")
        label = p["name"] + "-" + p["version"]
        catalog.append(f"{label}: {p.get('license') or 'see bundled license file'}")
        for src in chosen:
            contents[f"licenses/{label}/{src.relative_to(directory).as_posix()}"] = src
    try:
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as z:
            for rel, path in sorted(contents.items()):
                z.write(path, f"{prefix}/{rel}")
            z.writestr(f"{prefix}/THIRD-PARTY-NOTICES.txt", "\n".join(catalog) + "\n")
        with zipfile.ZipFile(temporary) as z:
            if z.testzip() is not None:
                raise RuntimeError("Windows ZIP integrity check failed")
        os.replace(temporary, output)
    finally:
        temporary.unlink(missing_ok=True)
    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    output.with_suffix(".zip.sha256").write_bytes(f"{digest}  {output.name}\n".encode("ascii"))
    print(f"{output.name} ({output.stat().st_size:,} bytes), SHA256 {digest}")


if __name__ == "__main__":
    main()
