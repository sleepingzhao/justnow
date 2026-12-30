use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=assets/justnow.rc");
    println!("cargo:rerun-if-changed=assets/justnow.ico");
    let target = env::var("TARGET").unwrap();
    if !target.contains("windows") {
        return;
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    // Keep Explorer's version properties in sync with the crate and release ZIP.
    let version = env!("CARGO_PKG_VERSION");
    let parts = [
        env!("CARGO_PKG_VERSION_MAJOR"),
        env!("CARGO_PKG_VERSION_MINOR"),
        env!("CARGO_PKG_VERSION_PATCH"),
        "0",
    ];
    assert!(parts.iter().all(|part| part.parse::<u16>().is_ok()));
    let script = out.join("justnow.rc");
    let template = include_str!("assets/justnow.rc");
    let icon = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("assets/justnow.ico");
    // rc.exe and windres resolve resources differently for a script in OUT_DIR.
    let icon = icon.to_string_lossy().replace('\\', "/");
    fs::write(
        &script,
        template
            .replace("@VERSION_TUPLE@", &parts.join(","))
            .replace("@VERSION@", version)
            .replace("@ICON@", &icon),
    )
    .expect("write Windows resource script");
    let (mut command, resource) = if target.ends_with("msvc") {
        let file = out.join("justnow.res");
        let mut c = Command::new("rc.exe");
        c.arg("/nologo").arg("/fo").arg(&file).arg(&script);
        (c, file)
    } else {
        let file = out.join("justnow-resource.o");
        let mut c = Command::new(if cfg!(windows) {
            "windres"
        } else {
            "x86_64-w64-mingw32-windres"
        });
        c.arg("-i")
            .arg(&script)
            .args(["-I", ".", "-O", "coff", "-o"])
            .arg(&file);
        (c, file)
    };
    assert!(
        command
            .status()
            .expect("Install the Windows SDK or MinGW windres")
            .success()
    );
    println!("cargo:rustc-link-arg={}", resource.display());
}
