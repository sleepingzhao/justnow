#!/usr/bin/env python3
"""Pack reviewed project paths only, preserving executable bits across Windows."""
from hashlib import sha256
from pathlib import Path
import os
import plistlib
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
INFO = plistlib.loads((ROOT / "macos/Resources/Info.plist").read_bytes())
NAME = f'JustNow-macOS-{INFO["CFBundleShortVersionString"]}-source'
EXECUTABLE = (".sh", ".command", ".py")
SOURCES = (
    "LICENSE", "licenses/README.md", "licenses/core-dependencies.txt", "licenses/Rust-licenses.html",
    "Cargo.toml", "Cargo.lock", "build.rs", ".gitattributes", ".gitignore", "README.md",
    "src/*.rs", "assets/justnow.rc", "assets/justnow.ico", "assets/justnow.manifest",
    "assets/mac-files*.png", "assets/mac-history*.png", "assets/windows-reopen.svg",
    "docs/*.md", "scripts/check.sh", "scripts/build.sh", "scripts/smoke.ps1", "scripts/browser_test.py",
    "scripts/package-macos-app.sh", "scripts/package-windows.py", "scripts/test-windows-package.ps1",
    "scripts/README-Windows.txt", ".github/workflows/*.yml",
    "scripts/package-macos.py", "crates/justnow-core/Cargo.toml", "crates/justnow-core/src/*.rs",
    "crates/justnow-core/include/JustNowCore.h", "crates/justnow-core/include/module.modulemap",
    "macos/.swift-format", "macos/README.md", "macos/Try.command", "macos/build.sh", "macos/Resources/Info.plist",
    "macos/Resources/JustNow.icns", "macos/Sources/Shared/*.swift", "macos/Sources/JustNow/*.swift", "macos/Sources/JustNow/AppKitCompatibility.h",
    "macos/Sources/Automation/*.swift", "macos/Tests/*.swift", "macos/Tests/Fixture.plist",
    "macos/Tests/upload.html", "macos/scripts/*.sh", "macos/scripts/prepare-libraries.py",
    "macos/prebuilt/SHA256SUMS", "macos/prebuilt/arm64/libjustnow_core.a",
    "macos/prebuilt/x86_64/libjustnow_core.a", "macos/prebuilt/NOTICE.txt", "macos/prebuilt/Rust-licenses.html",
)


def collect():
    files = {}
    for pattern in SOURCES:
        matched = list(ROOT.glob(pattern))
        if not matched:
            raise SystemExit(f"Missing {pattern}. Run macos/scripts/prepare-libraries.py first.")
        for path in matched:
            rel = path.relative_to(ROOT).as_posix()
            if path.is_symlink() or not path.is_file() or ROOT not in path.resolve().parents:
                raise SystemExit(f"Not a project file: {rel}")
            data = path.read_bytes()
            if rel.endswith(EXECUTABLE) and b"\r" in data:
                raise SystemExit(f"Restore Unix newlines in {rel}")
            files[rel] = data
    sums = files["macos/prebuilt/SHA256SUMS"].decode().splitlines()
    for entry in sums:
        digest, rel = entry.split("  ", 1)
        if sha256(files[rel]).hexdigest() != digest:
            raise SystemExit(f"Rebuild precompiled libraries after changing {rel}")
    return files


def main():
    files = collect()
    DIST.mkdir(exist_ok=True)
    out = DIST / (NAME + ".zip")
    with tempfile.TemporaryDirectory(dir=DIST) as stage:
        artifact = Path(stage) / out.name
        with zipfile.ZipFile(artifact, "w") as archive:
            for rel in sorted(files):
                item = zipfile.ZipInfo(f"{NAME}/{rel}", (2026, 1, 1, 0, 0, 0))
                item.create_system = 3
                item.external_attr = (0o100755 if rel.endswith(EXECUTABLE) else 0o100644) << 16
                archive.writestr(item, files[rel], compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
        with zipfile.ZipFile(artifact) as archive:
            if archive.testzip() is not None or len(archive.infolist()) != len(files):
                raise SystemExit("ZIP integrity check failed")
        os.replace(artifact, out)
    checksum = f"{sha256(out.read_bytes()).hexdigest()}  {out.name}\n"
    out.with_suffix(".zip.sha256").write_bytes(checksum.encode())
    print(f"{len(files)} files / {out.stat().st_size:,} bytes\n{checksum}", end="")


if __name__ == "__main__":
    main()
