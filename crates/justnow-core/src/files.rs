use std::{
    fs, io,
    path::{Path, PathBuf},
    time::{Duration, SystemTime},
};

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Entry {
    pub path: PathBuf,
    pub modified: SystemTime,
    pub origin: String,
}

impl Entry {
    pub fn name(&self) -> String {
        self.path
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned()
    }

    pub fn ext(&self) -> String {
        self.path
            .extension()
            .unwrap_or_default()
            .to_string_lossy()
            .to_ascii_lowercase()
    }
}

pub fn age(d: Duration) -> String {
    let s = d.as_secs();
    match s {
        0..60 => "刚刚".into(),
        60..3600 => format!("{} 分钟前", s / 60),
        3600..86400 => format!("{} 小时前", s / 3600),
        86400..2592000 => format!("{} 天前", s / 86400),
        2592000..31536000 => format!("{} 个月前", s / 2592000),
        _ => format!("{} 年前", s / 31536000),
    }
}

#[cfg(windows)]
fn is_hidden(meta: &fs::Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    meta.file_attributes() & 6 != 0
}
#[cfg(target_os = "macos")]
fn is_hidden(meta: &fs::Metadata) -> bool {
    use std::os::macos::fs::MetadataExt;
    meta.st_flags() & 0x8000 != 0 // UF_HIDDEN
}
#[cfg(not(any(windows, target_os = "macos")))]
fn is_hidden(_: &fs::Metadata) -> bool {
    false
}

#[derive(Default)]
pub struct Recent(Vec<Entry>);
impl Recent {
    pub fn entries(&self) -> &[Entry] {
        &self.0
    }
    pub fn into_entries(self) -> Vec<Entry> {
        self.0
    }

    /// Synchronous, top-level only. Symlinks and directories are never traversed.
    /// A missing or revoked scope doesn't discard results from the other folders.
    pub fn add_folder(&mut self, folder: &Path, origin: &str) -> io::Result<()> {
        let top = &mut self.0;
        let dir = fs::read_dir(folder)?;
        for item in dir.flatten() {
            let name = item.file_name().to_string_lossy().to_ascii_lowercase();
            if name.starts_with(['.', '~'])
                || name == "desktop.ini"
                || name == "thumbs.db"
                || matches!(
                    name.rsplit_once('.').map(|(_, e)| e),
                    Some(
                        "tmp"
                            | "part"
                            | "crdownload"
                            | "partial"
                            | "download"
                            | "lnk"
                            | "url"
                            | "opdownload"
                            | "aria2"
                    )
                )
            {
                continue;
            }
            let Ok(meta) = item.metadata() else { continue };
            // Skip hidden/system entries and folders. Directory enumeration is non-recursive.
            if !meta.is_file() || is_hidden(&meta) {
                continue;
            }
            let Ok(modified) = meta.modified() else {
                continue;
            };
            if top.len() == 10 && modified < top[9].modified {
                continue;
            }
            let path = item.path();
            if top.iter().any(|e| e.path == path) {
                continue;
            }
            let at = top.partition_point(|e| {
                e.modified > modified || (e.modified == modified && e.path < path)
            });
            if at < 10 {
                top.insert(
                    at,
                    Entry {
                        path,
                        modified,
                        origin: origin.to_owned(),
                    },
                );
                top.truncate(10);
            }
        }

        Ok(())
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::env;
    #[test]
    fn ages() {
        assert_eq!(age(Duration::from_secs(59)), "刚刚");
        assert_eq!(age(Duration::from_secs(60)), "1 分钟前");
        assert_eq!(age(Duration::from_secs(86400)), "1 天前");
    }
    #[test]
    fn latest_ten_and_ignore_partial() {
        let dir = env::temp_dir().join(format!("justnow-test-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        for i in 0..12 {
            fs::write(dir.join(format!("中文 {i}.txt")), b"test").unwrap();
        }
        fs::write(dir.join("a.crdownload"), b"unfinished").unwrap();
        fs::write(dir.join("~$edit.xlsx"), b"lock").unwrap();
        let mut recent = Recent::default();
        recent.add_folder(&dir, "下载").unwrap();
        let rows = recent.entries();
        assert_eq!(rows.len(), 10);
        assert!(rows.iter().all(|e| e.ext() == "txt"));
        assert!(rows.windows(2).all(|p| p[0].modified >= p[1].modified));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn distinct_roots_missing_directory_and_tied_times() {
        let dir = env::temp_dir().join(format!("justnow-tie-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let sub = dir.join("nested");
        fs::create_dir(&sub).unwrap();
        let files = [dir.join("b.txt"), dir.join("a.txt"), sub.join("桌面 3.txt")];
        let time = SystemTime::now() - Duration::from_secs(120);
        for f in &files {
            let file = fs::File::create_new(f).unwrap();
            file.set_modified(time).unwrap();
        }
        #[cfg(unix)]
        std::os::unix::fs::symlink(&files[2], dir.join("link")).unwrap();
        let mut scan = Recent::default();
        scan.add_folder(&dir, "root").unwrap();
        scan.add_folder(&dir, "again").unwrap();
        assert_eq!(scan.entries().len(), 2);
        assert!(scan.add_folder(&dir.join("missing"), "missing").is_err());
        scan.add_folder(&sub, "nested").unwrap();
        assert_eq!(scan.entries().len(), 3);
        assert_eq!(scan.entries()[0].name(), "a.txt");
        assert_eq!(scan.entries()[2].origin, "nested");
        fs::remove_dir_all(dir).unwrap();
    }
}
