use std::{
    env, fs,
    io::{self, BufWriter, Write},
    path::{Path, PathBuf},
    time::SystemTime,
};

pub const MAX_PIXELS: u64 = 40_000_000;

fn cache() -> PathBuf {
    env::temp_dir().join("JustNow").join("images")
}

pub fn save_rgba(width: u32, height: u32, bytes: &[u8]) -> io::Result<PathBuf> {
    save_in(&cache(), width, height, bytes)
}

fn save_in(dir: &Path, width: u32, height: u32, bytes: &[u8]) -> io::Result<PathBuf> {
    let count = u64::from(width) * u64::from(height);
    if count == 0 || count > MAX_PIXELS || count * 4 != bytes.len() as u64 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid pixel buffer",
        ));
    }
    fs::create_dir_all(dir)?;
    let ts = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let path = dir.join(format!("JustNow-{ts}.png"));
    let mut opts = fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let mut file = BufWriter::new(opts.open(&path)?);
    let result = (|| -> io::Result<()> {
        let mut enc = png::Encoder::new(&mut file, width, height);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        enc.set_compression(png::Compression::Fast);
        let mut writer = enc.write_header()?;
        writer.write_image_data(bytes)?;
        writer.finish()?;
        file.flush()
    })();
    if let Err(e) = result {
        drop(file);
        let _ = fs::remove_file(&path);
        return Err(e);
    }
    Ok(path)
}

pub fn cleanup() {
    cleanup_in(&cache());
}

fn cleanup_in(dir: &Path) {
    let Ok(files) = fs::read_dir(dir) else { return };
    for f in files.flatten() {
        let name = f.file_name();
        let s = name.to_string_lossy();
        let owned = s
            .strip_prefix("JustNow-")
            .and_then(|v| v.strip_suffix(".png"))
            .is_some_and(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit()));
        if owned
            && f.metadata().is_ok_and(|m| {
                m.is_file()
                    && m.modified()
                        .ok()
                        .and_then(|x| x.elapsed().ok())
                        .is_some_and(|t| t.as_secs() > 48 * 3600)
            })
        {
            let _ = fs::remove_file(f.path());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn invalid_size_is_rejected_before_creating_a_file() {
        assert!(save_rgba(1, 1, &[]).is_err());
        assert!(save_rgba(0, 0, &[]).is_err());
        assert!(save_rgba(u32::MAX, u32::MAX, &[]).is_err());
    }
    #[test]
    fn preserves_alpha_and_only_cleans_expired_generated_images() {
        let dir = env::temp_dir().join(format!("justnow-images-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let data = [2, 250, 4, 80, 44, 11, 33, 255];
        let path = save_in(&dir, 2, 1, &data).unwrap();
        let original = fs::read(&path).unwrap();
        let mut reader = png::Decoder::new(std::io::Cursor::new(original))
            .read_info()
            .unwrap();
        let mut out = [0u8; 8];
        reader.next_frame(&mut out).unwrap();
        assert_eq!(out, data);
        let other = dir.join("JustNow-picture.png");
        fs::write(&other, b"not ours").unwrap();
        cleanup_in(&dir);
        assert!(path.exists());
        for p in [&other, &path] {
            fs::OpenOptions::new()
                .write(true)
                .open(p)
                .unwrap()
                .set_modified(SystemTime::now() - std::time::Duration::from_secs(49 * 3600))
                .unwrap();
        }
        cleanup_in(&dir);
        assert!(!path.exists() && other.exists());
        fs::remove_file(other).unwrap();
        fs::remove_dir(dir).unwrap();
    }
}
