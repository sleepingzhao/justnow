use justnow_core::Recent;
pub use justnow_core::{Entry, age, cleanup};
use std::{
    ffi::OsString,
    os::windows::ffi::OsStringExt,
    path::{Path, PathBuf},
    ptr::null_mut,
};
use windows_sys::{
    Win32::{System::Com::CoTaskMemFree, UI::Shell::*},
    core::GUID,
};

fn known(id: &GUID) -> Option<PathBuf> {
    let mut raw = null_mut();
    unsafe {
        if SHGetKnownFolderPath(id, KF_FLAG_DONT_VERIFY as u32, null_mut(), &mut raw) < 0
            || raw.is_null()
        {
            return None;
        }
        let mut n = 0;
        while *raw.add(n) != 0 {
            n += 1;
        }
        let path = OsString::from_wide(std::slice::from_raw_parts(raw, n));
        CoTaskMemFree(raw.cast());
        Some(path.into())
    }
}

fn sources(custom: Option<&Path>) -> Vec<(PathBuf, String)> {
    if let Some(dir) = custom {
        return vec![(
            dir.to_owned(),
            dir.file_name().unwrap_or_default().to_string_lossy().into(),
        )];
    }
    let mut sources = vec![];
    for (id, name) in [
        (FOLDERID_Downloads, "下载"),
        (FOLDERID_Desktop, "桌面"),
        (FOLDERID_Documents, "文档"),
        (FOLDERID_Screenshots, "屏幕截图"),
        (FOLDERID_Pictures, "图片"),
    ] {
        if let Some(dir) = known(&id) {
            sources.push((dir, name.into()));
        }
    }
    sources
}

pub fn scan(custom: Option<&Path>) -> Vec<Entry> {
    let mut recent = Recent::default();
    for (dir, label) in sources(custom) {
        let _ = recent.add_folder(&dir, &label);
    }
    recent.into_entries()
}
