//! Windows-only clipboard ownership, preferences and foreground checks.
use crate::{
    app::wide,
    clip,
    history::{History, MAX_TEXT, Payload, excluded, shortcut_letter},
    history_image::Screenshot,
};
use std::{
    ffi::OsString,
    os::windows::ffi::{OsStrExt, OsStringExt},
    path::PathBuf,
    ptr::null_mut,
};
use windows_sys::{
    Win32::{
        Foundation::*,
        System::{
            DataExchange::*,
            Memory::*,
            Ole::{CF_BITMAP, CF_DIB, CF_HDROP, CF_UNICODETEXT},
            Registry::*,
        },
        UI::{
            Controls::Dialogs::*, Input::KeyboardAndMouse::*, Shell::DragQueryFileW,
            WindowsAndMessaging::*,
        },
    },
    core::w,
};

pub const HOTKEY: i32 = 0x4a4e;
const KEY: *const u16 = w!("Software\\JustNow");
const VALUE: *const u16 = w!("ClipboardPreferences");

pub struct Recorder {
    pub enabled: bool,
    pub paused: bool,
    pub key: char,
    pub excluded: Vec<String>,
    pub history: History,
    pub registered: bool,
    listening: bool,
    last: u32,
}

impl Recorder {
    pub fn load() -> Self {
        let mut buf = [0u16; 8192];
        let mut len = size_of_val(&buf) as u32;
        let ok = unsafe {
            RegGetValueW(
                HKEY_CURRENT_USER,
                KEY,
                VALUE,
                RRF_RT_REG_SZ,
                null_mut(),
                buf.as_mut_ptr().cast(),
                &mut len,
            )
        } == ERROR_SUCCESS;
        let data = if ok {
            String::from_utf16_lossy(&buf[..(len as usize / 2).saturating_sub(1)])
        } else {
            String::new()
        };
        let mut lines = data.lines();
        let state = lines.next();
        let paused = state == Some("paused");
        let enabled = paused || state == Some("enabled");
        // The old paste preference occupied line two. Keep the saved letter
        // and exclusions at their existing positions when upgrading.
        lines.next();
        let key = shortcut_letter(lines.next());
        Self {
            enabled,
            paused,
            key,
            excluded: lines.map(String::from).collect(),
            history: History::default(),
            registered: false,
            listening: false,
            last: 0,
        }
    }

    pub fn save(&self) -> bool {
        // Never write a history entry, search string or clipboard value to settings.
        let bytes = wide(&format!(
            "{}\n\n{}\n{}",
            if !self.enabled {
                "off"
            } else if self.paused {
                "paused"
            } else {
                "enabled"
            },
            self.key,
            self.excluded.join("\n")
        ));
        bytes.len() <= 8192
            && unsafe {
                RegSetKeyValueW(
                    HKEY_CURRENT_USER,
                    KEY,
                    VALUE,
                    REG_SZ,
                    bytes.as_ptr().cast(),
                    size_of_val(bytes.as_slice()) as u32,
                )
            } == ERROR_SUCCESS
    }

    pub fn sync(&mut self, hwnd: HWND, companion: bool) -> bool {
        let want = companion || (self.enabled && !self.paused);
        if want != self.listening {
            unsafe {
                if want {
                    if AddClipboardFormatListener(hwnd) == 0 {
                        return false;
                    }
                } else {
                    RemoveClipboardFormatListener(hwnd);
                }
            }
            self.listening = want;
        }
        true
    }
    pub fn reset(&mut self) {
        self.last = if self.enabled {
            unsafe { GetClipboardSequenceNumber() }
        } else {
            0
        };
    }

    pub fn bind(&mut self, hwnd: HWND, key: char) -> bool {
        unsafe {
            if self.registered {
                UnregisterHotKey(hwnd, HOTKEY);
                self.registered = false;
            }
            if self.enabled {
                let register = |letter| {
                    RegisterHotKey(
                        hwnd,
                        HOTKEY,
                        MOD_CONTROL | MOD_ALT | MOD_NOREPEAT,
                        letter as u32,
                    ) != 0
                };
                if !register(key) {
                    self.registered = self.key != key && register(self.key);
                    return false;
                }
                self.registered = true;
            }
        }
        self.key = key;
        true
    }

    pub fn stop(&mut self, hwnd: HWND) {
        self.enabled = false;
        self.sync(hwnd, false);
        self.bind(hwnd, self.key);
        self.history.rows.clear();
    }

    pub fn record(&mut self, hwnd: HWND) -> bool {
        if !self.enabled || self.paused {
            return false;
        }
        unsafe {
            let serial = GetClipboardSequenceNumber();
            if serial == self.last || serial == 0 {
                return false;
            }
            let owner = GetClipboardOwner();
            if owner == hwnd
                || !permitted(GetForegroundWindow(), &self.excluded)
                || (!owner.is_null() && !permitted(owner, &self.excluded))
            {
                self.last = serial;
                return false;
            }
            if OpenClipboard(hwnd) == 0 {
                return false;
            }
            let guard = OpenBoard;
            if GetClipboardSequenceNumber() != serial || GetClipboardOwner() != owner {
                return false;
            }
            self.last = serial;
            for marker in [
                "ExcludeClipboardContentFromMonitorProcessing",
                "CanIncludeInClipboardHistory",
                "Clipboard Viewer Ignore",
                "Password Safe Clipboard Viewer Ignore",
                "KeePassPassword",
            ] {
                let format = RegisterClipboardFormatW(wide(marker).as_ptr());
                if format != 0 && IsClipboardFormatAvailable(format) != 0 {
                    if marker == "CanIncludeInClipboardHistory"
                        && read_block(format, 64)
                            .is_some_and(|d| d.starts_with(&1u32.to_le_bytes()))
                    {
                        continue;
                    }
                    return false;
                }
            }
            let item = if IsClipboardFormatAvailable(CF_HDROP as u32) != 0 {
                read_file()
            } else if IsClipboardFormatAvailable(CF_BITMAP as u32) != 0 {
                clip::history_bitmap()
            } else if IsClipboardFormatAvailable(CF_UNICODETEXT as u32) != 0 {
                read_block(CF_UNICODETEXT as u32, MAX_TEXT * 2 + 32).and_then(|bytes| {
                    let units: Vec<_> = bytes
                        .as_chunks::<2>()
                        .0
                        .iter()
                        .map(|p| u16::from_le_bytes([p[0], p[1]]))
                        .take_while(|v| *v != 0)
                        .collect();
                    String::from_utf16(&units).ok().map(Payload::Text)
                })
            } else {
                None
            };
            let stable = GetClipboardSequenceNumber() == serial;
            drop(guard);
            if stable && let Some(value) = item {
                self.history.insert(value);
                return true;
            }
            false
        }
    }

    pub fn copy(&mut self, hwnd: HWND, value: &Payload) -> Option<u32> {
        // Prepare every representation before opening or emptying the board.
        // PNG goes first for rich editors. A failed optional format must
        // never prevent us from offering the regular Windows bitmap.
        let png = if let Payload::Image {
            width,
            height,
            bgra,
        } = value
        {
            let format = unsafe { RegisterClipboardFormatW(w!("PNG")) };
            let image = Screenshot::new(*width, *height, bgra)?;
            (format != 0)
                .then(|| image.png().ok())
                .flatten()
                .and_then(|data| ClipboardBlock::new(format, &data))
        } else {
            None
        };
        let (format, data) = encode(value)?;
        let primary = ClipboardBlock::new(format as u32, &data)?;
        drop(data);
        unsafe {
            if OpenClipboard(hwnd) == 0 {
                return None;
            }
            let guard = OpenBoard;
            if EmptyClipboard() == 0 {
                return None;
            }
            let has_png = png.is_some_and(ClipboardBlock::publish);
            if !primary.publish() && !has_png {
                return None;
            }
            // Closing the clipboard can add synthesized formats. Snapshot the
            // final sequence only if our window still owns the contents.
            drop(guard);
            let version = GetClipboardSequenceNumber();
            self.last = if GetClipboardOwner() == hwnd {
                version
            } else {
                0
            };
            Some(self.last)
        }
    }
}

// Windows takes ownership only after SetClipboardData succeeds.
struct ClipboardBlock {
    format: u32,
    handle: HGLOBAL,
}

impl ClipboardBlock {
    fn new(format: u32, bytes: &[u8]) -> Option<Self> {
        unsafe {
            let handle = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes.len());
            if handle.is_null() {
                return None;
            }
            let block = Self { format, handle };
            let ptr = GlobalLock(handle);
            if ptr.is_null() {
                return None;
            }
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr.cast(), bytes.len());
            GlobalUnlock(handle);
            Some(block)
        }
    }

    fn publish(self) -> bool {
        if unsafe { SetClipboardData(self.format, self.handle) }.is_null() {
            return false;
        }
        std::mem::forget(self);
        true
    }
}

impl Drop for ClipboardBlock {
    fn drop(&mut self) {
        unsafe {
            GlobalFree(self.handle);
        }
    }
}

struct OpenBoard;
impl Drop for OpenBoard {
    fn drop(&mut self) {
        unsafe {
            CloseClipboard();
        }
    }
}

fn permitted(hwnd: HWND, blocked: &[String]) -> bool {
    crate::app::window_process(hwnd).is_some_and(|(_, path)| {
        path.file_name()
            .is_some_and(|name| !excluded(&name.to_string_lossy(), blocked))
    })
}

fn read_block(format: u32, limit: usize) -> Option<Vec<u8>> {
    unsafe {
        let handle = GetClipboardData(format);
        if handle.is_null() {
            return None;
        }
        let n = GlobalSize(handle);
        if n == 0 || n > limit {
            return None;
        }
        let data = GlobalLock(handle);
        if data.is_null() {
            return None;
        }
        let result = std::slice::from_raw_parts(data.cast::<u8>(), n).to_vec();
        GlobalUnlock(handle);
        Some(result)
    }
}

fn read_file() -> Option<Payload> {
    unsafe {
        let drop = GetClipboardData(CF_HDROP as u32);
        if drop.is_null() || DragQueryFileW(drop, u32::MAX, null_mut(), 0) != 1 {
            return None;
        }
        let len = DragQueryFileW(drop, 0, null_mut(), 0);
        if len == 0 || len > 32767 {
            return None;
        }
        let mut buf = vec![0u16; len as usize + 1];
        if DragQueryFileW(drop, 0, buf.as_mut_ptr(), len + 1) != len {
            return None;
        }
        let path = PathBuf::from(OsString::from_wide(&buf[..len as usize]));
        path.is_absolute().then_some(Payload::File(path))
    }
}

fn encode(value: &Payload) -> Option<(u16, Vec<u8>)> {
    Some(match value {
        Payload::Text(text) => (
            CF_UNICODETEXT,
            wide(text).into_iter().flat_map(u16::to_le_bytes).collect(),
        ),
        Payload::File(path) => {
            if !path.is_file() {
                return None;
            }
            // DROPFILES: 20-byte header, Unicode path list with double terminator.
            let mut data = vec![0; 20];
            data[0] = 20;
            data[16] = 1;
            data.extend(
                path.as_os_str()
                    .encode_wide()
                    .chain([0, 0])
                    .flat_map(u16::to_le_bytes),
            );
            (CF_HDROP, data)
        }
        Payload::Image {
            width,
            height,
            bgra,
        } => (CF_DIB, Screenshot::new(*width, *height, bgra)?.dib()),
    })
}

pub fn choose_exclusion(hwnd: HWND) -> Option<String> {
    let mut path = [0u16; 2048];
    let mut ofn = OPENFILENAMEW {
        lStructSize: size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: hwnd,
        lpstrTitle: w!("选择不记录剪贴板的应用"),
        lpstrFilter: w!("应用程序\0*.exe\0\0"),
        lpstrFile: path.as_mut_ptr(),
        nMaxFile: path.len() as u32,
        Flags: OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR | OFN_DONTADDTORECENT,
        ..Default::default()
    };
    if unsafe { GetOpenFileNameW(&mut ofn) } == 0 {
        return None;
    }
    let path = String::from_utf16_lossy(&path[..path.iter().position(|c| *c == 0)?]);
    let name = path.rsplit('\\').next()?.to_lowercase();
    name.ends_with(".exe").then_some(name)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_are_bounded_and_self_contained() {
        let (fmt, data) = encode(&Payload::Text("项目".into())).unwrap();
        assert_eq!(fmt, CF_UNICODETEXT);
        assert_eq!(data, vec![0x79, 0x98, 0xee, 0x76, 0, 0]);
        let (fmt, data) = encode(&Payload::Image {
            width: 1,
            height: 1,
            bgra: vec![1, 2, 3, 255].into(),
        })
        .unwrap();
        assert_eq!(fmt, CF_DIB);
        assert_eq!(data.len(), 44);
        assert_eq!(&data[8..12], &1i32.to_le_bytes());
        assert_eq!(&data[40..], &[1, 2, 3, 255]);
        let (fmt, data) = encode(&Payload::File(std::env::current_exe().unwrap())).unwrap();
        assert_eq!(fmt, CF_HDROP);
        assert_eq!(data[0], 20);
        assert_eq!(data[16], 1);
        assert!(data.ends_with(&[0; 4]));
    }
}
