use crate::demo;
use std::{os::windows::ffi::OsStrExt, path::Path};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    UI::{
        Controls::{cmb13, edt1},
        HiDpi::*,
        Input::KeyboardAndMouse::IsWindowEnabled,
        WindowsAndMessaging::*,
    },
};

#[derive(Debug, Copy, Clone, PartialEq, Eq)]
pub struct Dialog {
    pub hwnd: HWND,
    process: u32,
    filename: Filename,
    open: HWND,
}

#[derive(Debug, Copy, Clone, PartialEq, Eq)]
enum Filename {
    Demo,
    External(HWND),
}

fn class(hwnd: HWND) -> String {
    let mut s = [0; 96];
    let n = unsafe { GetClassNameW(hwnd, s.as_mut_ptr(), s.len() as i32) };
    String::from_utf16_lossy(&s[..n as usize])
}

fn send(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> Option<usize> {
    let mut r = 0;
    let ok = unsafe {
        SendMessageTimeoutW(
            hwnd,
            msg,
            w,
            l,
            SMTO_ABORTIFHUNG | SMTO_BLOCK | SMTO_ERRORONEXIT,
            300,
            &mut r,
        )
    };
    (ok != 0).then_some(r)
}
pub(crate) fn text(hwnd: HWND) -> Option<String> {
    let mut s = [0; 128];
    let n = send(hwnd, WM_GETTEXT, s.len(), s.as_mut_ptr() as isize)?;
    Some(String::from_utf16_lossy(&s[..n.min(s.len())]))
}
fn is_open(caption: &str, title: &str) -> bool {
    let title = title.to_ascii_lowercase();
    if [
        "另存",
        "保存",
        "另存為",
        "儲存",
        "save as",
        "save file",
        "选择文件夹",
        "選擇資料夾",
        "select folder",
    ]
    .iter()
    .any(|s| title.contains(s))
    {
        return false;
    }
    let s = caption.replace('&', "").to_lowercase();
    let name = s.split(['(', '（']).next().unwrap_or("").trim();
    matches!(
        name,
        "打开"
            | "開啟"
            | "開く"
            | "open"
            | "öffnen"
            | "ouvrir"
            | "abrir"
            | "열기"
            | "открыть"
            | "apri"
            | "上传"
            | "上傳"
            | "upload"
            | "选择文件"
            | "select file"
    )
}

#[derive(Default)]
struct Controls {
    edit: HWND,
    view: bool,
    demo: bool,
}

fn filename_edit(child: HWND, demo: bool) -> bool {
    unsafe {
        let parent = GetParent(child);
        let id = GetDlgCtrlID(child);
        // The filename edit can sit inside ComboBoxEx32 -> ComboBox -> Edit.
        // An unadorned edt1 is also used in unrelated dialogs, so restrict
        // that form to the exact chooser registered by our own demo.
        IsWindowVisible(child) != 0
            && ((demo && id == edt1 as i32)
                || id == cmb13 as i32
                || GetDlgCtrlID(parent) == cmb13 as i32
                || (class(parent) == "ComboBox" && GetDlgCtrlID(GetParent(parent)) == cmb13 as i32))
    }
}
unsafe extern "system" fn find_child(child: HWND, data: LPARAM) -> i32 {
    // EnumChildWindows is synchronous. The caller owns the Controls for the full call.
    let found = unsafe { &mut *(data as *mut Controls) };
    match class(child).as_str() {
        "Edit" if filename_edit(child, found.demo) => found.edit = child,
        "SHELLDLL_DefView" | "DirectUIHWND" => found.view = true,
        _ => {}
    }
    (found.edit.is_null() || !(found.demo || found.view)) as i32
}

fn find_filename(hwnd: HWND, demo: bool) -> Option<HWND> {
    let mut controls = Controls {
        demo,
        ..Default::default()
    };
    unsafe {
        EnumChildWindows(
            hwnd,
            Some(find_child),
            (&mut controls as *mut Controls) as isize,
        );
    }
    (!controls.edit.is_null() && (demo || controls.view)).then_some(controls.edit)
}

impl Dialog {
    pub fn detect(hwnd: HWND) -> Option<Self> {
        unsafe {
            if hwnd.is_null()
                || class(hwnd) != "#32770"
                || IsWindowVisible(hwnd) == 0
                || IsIconic(hwnd) != 0
                || IsWindowEnabled(hwnd) == 0
            {
                return None;
            }
            let mut process = 0;
            let open = GetDlgItem(hwnd, IDOK);
            if GetWindowThreadProcessId(hwnd, &mut process) == 0 || open.is_null() {
                return None;
            }
            let filename = if process == std::process::id() {
                // The registered trial is known to be an Open dialog. Show
                // its real companion without waiting for Shell view details.
                // Never attach to our other windows (e.g. application exclusions).
                if !demo::is_chooser(hwnd) {
                    return None;
                }
                Filename::Demo
            } else {
                if class(open) != "Button" || !is_open(&text(open)?, &text(hwnd)?) {
                    return None;
                }
                Filename::External(find_filename(hwnd, false)?)
            };
            Some(Self {
                hwnd,
                process,
                filename,
                open,
            })
        }
    }

    fn edit(&self) -> Option<HWND> {
        match self.filename {
            Filename::External(handle) => Some(handle),
            Filename::Demo => find_filename(self.hwnd, true),
        }
    }

    pub fn pick(&self, path: &Path, confirm: bool) -> Result<(), &'static str> {
        let path16: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
        // Match the scanner: do not follow a link that replaced a displayed file.
        if !path.is_absolute() || !path.symlink_metadata().is_ok_and(|m| m.is_file()) {
            return Err("文件已移动或不可用");
        }
        if unsafe { GetForegroundWindow() } != self.hwnd || Self::detect(self.hwnd) != Some(*self) {
            return Err("文件窗口已切换，请重新选择");
        }
        let edit = self.edit().ok_or("文件框尚未就绪，请稍后重试")?;
        if send(edit, WM_SETTEXT, 0, path16.as_ptr() as isize) != Some(1) {
            return Err("无法填入路径，请检查应用权限");
        }
        if confirm {
            return Ok(());
        }
        // Confirm the exact path again before asking the native dialog to open it.
        let mut check = vec![0u16; path16.len() + 1];
        let len = send(edit, WM_GETTEXT, check.len(), check.as_mut_ptr() as isize);
        if len != Some(path16.len() - 1)
            || check[..path16.len()] != path16
            || unsafe { GetForegroundWindow() != self.hwnd || IsWindowEnabled(self.open) == 0 }
            || Self::detect(self.hwnd) != Some(*self)
            || self.edit() != Some(edit)
        {
            return Err("请检查文件名，手动点击「打开」");
        }
        if send(self.open, BM_CLICK, 0, 0).is_none() {
            return Err("请在原窗口确认选择");
        }
        Ok(())
    }
}

#[derive(PartialEq, Copy, Clone, Debug)]
pub enum Surface {
    Panel(usize),
    Reopen,
}

#[derive(PartialEq, Copy, Clone, Debug)]
pub struct Place {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
    pub dpi: u32,
    pub surface: Surface,
}
pub const WIDTH: i32 = 336;
pub const BASE: i32 = 178;
pub const ROW: i32 = 48;

impl Dialog {
    pub fn alive(self) -> bool {
        unsafe {
            let mut pid = 0;
            GetWindowThreadProcessId(self.hwnd, &mut pid) != 0
                && pid == self.process
                && IsChild(self.hwnd, self.open) != 0
                && match self.filename {
                    Filename::Demo => demo::is_chooser(self.hwnd),
                    Filename::External(edit) => IsChild(self.hwnd, edit) != 0,
                }
        }
    }

    pub fn placement(self, compact: bool) -> Option<Place> {
        unsafe {
            let monitor = MonitorFromWindow(self.hwnd, MONITOR_DEFAULTTONEAREST);
            let mut rect = RECT::default();
            let mut info = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            if GetWindowRect(self.hwnd, &mut rect) == 0 || GetMonitorInfoW(monitor, &mut info) == 0
            {
                return None;
            }
            let mut dx = 0;
            let mut dy = 0;
            let dpi = if GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dx, &mut dy) >= 0 {
                dx
            } else {
                GetDpiForWindow(self.hwnd)
            }
            .max(96);
            if !compact {
                return Some(layout(rect, info.rcWork, dpi));
            }
            let mut open = RECT::default();
            if GetWindowRect(self.open, &mut open) == 0 {
                return None;
            }
            let mut row = ButtonRow {
                dialog: self.hwnd,
                open,
                occupied: vec![],
            };
            EnumChildWindows(
                self.hwnd,
                Some(find_neighbors),
                (&mut row as *mut ButtonRow) as isize,
            );
            Some(row.button(rect, info.rcWork, dpi))
        }
    }
}

// The button is our own non-activating popup. Keep it inside an empty part of
// the native command row, with no cross-process parenting or control changes.
struct ButtonRow {
    dialog: HWND,
    open: RECT,
    occupied: Vec<(i32, i32)>,
}

unsafe extern "system" fn find_neighbors(child: HWND, data: LPARAM) -> i32 {
    // EnumChildWindows finishes all callbacks before returning to placement().
    let row = unsafe { &mut *(data as *mut ButtonRow) };
    let mut r = RECT::default();
    unsafe {
        if GetParent(child) == row.dialog
            && IsWindowVisible(child) != 0
            && GetWindowRect(child, &mut r) != 0
            && r.bottom > row.open.top
            && r.top < row.open.bottom
        {
            row.occupied.push((r.left, r.right));
        }
    }
    1
}

impl ButtonRow {
    fn button(mut self, frame: RECT, work: RECT, dpi: u32) -> Place {
        let px = |v: i32| (v * dpi as i32 + 48) / 96;
        let w = px(94);
        let h = (self.open.bottom - self.open.top - px(2)).clamp(px(20), px(30));
        let gap = px(10);
        let y = self.open.top + (self.open.bottom - self.open.top - h) / 2;
        let make = |x: i32, y: i32| Place {
            x,
            y,
            w,
            h,
            dpi,
            surface: Surface::Reopen,
        };
        if y >= work.top && y + h <= work.bottom {
            let left = (frame.left + px(16)).max(work.left + gap);
            let right = (frame.right - px(16)).min(work.right - gap);
            self.occupied.push((self.open.left, self.open.right));
            self.occupied.sort_unstable();
            let mut start = left;
            let mut best = None;
            // Find the nearest slot on either side, accounting for extra
            // controls such as Tools, Read-only and mirrored layouts.
            for (a, b) in self
                .occupied
                .into_iter()
                .chain([(right + gap, right + gap)])
            {
                let end = (a - gap).min(right);
                if end - start >= w {
                    let x = (self.open.left - gap - w).clamp(start, end - w);
                    // Measure edge-to-edge. Equal spacing should prefer the slot
                    // before Open, even if the two buttons have different widths.
                    let distance = (self.open.left - x - w).max(x - self.open.right);
                    if best.is_none_or(|(d, _)| distance < d) {
                        best = Some((distance, x));
                    }
                }
                start = start.max(b + gap);
            }
            if let Some((_, x)) = best {
                return make(x, y);
            }
        }
        // Very small or customized dialogs may not have any free space.
        // Prefer docking outside the frame to masking an action.
        let y = y.clamp(work.top, (work.bottom - h).max(work.top));
        if frame.right + gap + w <= work.right && frame.right >= work.left {
            return make(frame.right + gap, y);
        }
        if frame.left - gap - w >= work.left && frame.left <= work.right {
            return make(frame.left - gap - w, y);
        }
        let x =
            ((frame.left + frame.right - w) / 2).clamp(work.left, (work.right - w).max(work.left));
        let top = if frame.bottom + gap + h <= work.bottom {
            frame.bottom + gap
        } else if frame.top - gap - h >= work.top {
            frame.top - gap - h
        } else {
            frame.top + px(9)
        };
        make(x, top.clamp(work.top, (work.bottom - h).max(work.top)))
    }
}

fn layout(r: RECT, a: RECT, dpi: u32) -> Place {
    let px = |v: i32| (v * dpi as i32 + 48) / 96;
    let rows =
        (((a.bottom - a.top - 2 * px(8)) * 96 / dpi as i32 - BASE) / ROW).clamp(1, 10) as usize;
    let w = px(WIDTH);
    let h = px(BASE + ROW * rows as i32);
    let gap = px(6);
    let x = if r.right + gap + w <= a.right - gap {
        r.right + gap
    } else if r.left - gap - w >= a.left + gap {
        r.left - gap - w
    } else if a.right - r.right >= r.left - a.left {
        a.right - w - gap
    } else {
        a.left + gap
    };
    Place {
        x: x.clamp(a.left, (a.right - w).max(a.left)),
        y: r.top
            .clamp(a.top + gap, (a.bottom - h - gap).max(a.top + gap)),
        w,
        h,
        dpi,
        surface: Surface::Panel(rows),
    }
}

pub fn is_candidate(hwnd: HWND) -> bool {
    class(hwnd) == "#32770"
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_open() {
        assert!(is_open("打开(&O)", "选择要上传的文件"));
        assert!(is_open("&Open", "Open"));
        assert!(!is_open("Open", "Save As"));
        assert!(!is_open("保存(&S)", "保存"));
        assert!(!is_open("选择文件夹", "浏览"));
    }
    fn row(open: RECT, occupied: Vec<(i32, i32)>) -> ButtonRow {
        ButtonRow {
            dialog: std::ptr::null_mut(),
            open,
            occupied,
        }
    }

    #[test]
    fn reopen_button_finds_free_space_next_to_open() {
        let work = RECT {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1040,
        };
        let frame = RECT {
            left: 60,
            top: 80,
            right: 1020,
            bottom: 620,
        };
        let open = RECT {
            left: 807,
            top: 574,
            right: 895,
            bottom: 600,
        };
        let p = row(open, vec![(907, 995)]).button(frame, work, 96);
        assert_eq!(p.surface, Surface::Reopen);
        assert_eq!(p.x + p.w + 10, open.left);
        assert_eq!(p.y * 2 + p.h, open.top + open.bottom);
        let moved = row(open, vec![(907, 995), (660, 800)]).button(frame, work, 96);
        assert_eq!(moved.x + moved.w + 10, 660);
        let fallback = row(open, vec![(60, 1020)]).button(frame, work, 96);
        assert!(fallback.x >= frame.right && fallback.x + fallback.w <= work.right);
    }

    #[test]
    fn reopen_button_hidpi_negative_monitor_and_offscreen() {
        let work = RECT {
            left: -2560,
            top: -120,
            right: 0,
            bottom: 1350,
        };
        let frame = RECT {
            left: -2200,
            top: 30,
            right: -600,
            bottom: 980,
        };
        let open = RECT {
            left: -980,
            top: 906,
            right: -848,
            bottom: 945,
        };
        let p = row(open, vec![]).button(frame, work, 144);
        assert_eq!((p.w, p.h), (141, 36));
        assert!(
            p.x >= frame.left
                && p.x + p.w < open.left
                && p.y >= open.top
                && p.y + p.h <= open.bottom
        );
        let clipped = row(
            RECT {
                top: 1780,
                bottom: 1819,
                ..open
            },
            vec![],
        )
        .button(frame, work, 144);
        assert!(clipped.y >= work.top && clipped.y + clipped.h <= work.bottom);
        let mirrored = row(
            RECT {
                left: -2150,
                right: -2018,
                ..open
            },
            vec![],
        )
        .button(frame, work, 144);
        assert!(mirrored.x > -2018 && mirrored.x + mirrored.w <= frame.right);
    }

    #[test]
    fn monitor_fit() {
        let a = RECT {
            left: -1920,
            top: 0,
            right: 0,
            bottom: 1040,
        };
        let r = RECT {
            left: -1000,
            top: 600,
            right: -100,
            bottom: 980,
        };
        let p = layout(r, a, 144);
        assert!(p.x + p.w <= r.left && p.y + p.h <= a.bottom && p.x >= a.left);
        assert_eq!(
            layout(r, RECT { bottom: 600, ..a }, 144).surface,
            Surface::Panel(4)
        );
    }
}
