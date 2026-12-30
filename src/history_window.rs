//! The history popup takes keyboard focus only after an explicit invocation.
//! It has its own window, separate from the non-activating dialog companion.
use crate::{app::wide, clip, files, history::Payload, history_win::Recorder, panel};
use std::{
    path::PathBuf,
    ptr::{null, null_mut},
    time::{Duration, Instant},
};
use windows_sys::{
    Win32::{
        Foundation::*,
        Graphics::Gdi::*,
        System::{DataExchange::GetClipboardSequenceNumber, LibraryLoader::GetModuleHandleW},
        UI::{
            Controls::{
                DRAWITEMSTRUCT, EM_SETCUEBANNER, EM_SETLIMITTEXT, EM_SETMARGINS, ODS_SELECTED,
            },
            HiDpi::*,
            Input::KeyboardAndMouse::*,
            WindowsAndMessaging::*,
        },
    },
    core::w,
};

// Direct2D uses RGB, while Win32 COLORREF stores the red channel first.
fn colorref(rgb: u32) -> u32 {
    rgb.swap_bytes() >> 8
}

const SEARCH: usize = 11;
const CLIPS: usize = 12;
const FILES: usize = 13;
const STARS: usize = 14;
const LIST: usize = 15;
const STAR: usize = 16;
const REMOVE: usize = 17;
const ERASE: usize = 18;
const PAUSE: usize = 19;
const PASTE_TIMER: usize = 21;
const NOTICE_TIMER: usize = 22;

#[derive(Clone, PartialEq, Eq)]
enum Key {
    Clip(u64),
    File(PathBuf),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Origin {
    window: HWND,
    field: HWND,
    pid: u32,
}
impl Origin {
    pub(crate) fn current() -> Option<Self> {
        unsafe {
            let window = GetForegroundWindow();
            let mut pid = 0;
            let thread = GetWindowThreadProcessId(window, &mut pid);
            let mut gui = GUITHREADINFO {
                cbSize: size_of::<GUITHREADINFO>() as u32,
                ..Default::default()
            };
            if thread == 0
                || pid == std::process::id()
                || GetGUIThreadInfo(thread, &mut gui) == 0
                || gui.hwndFocus.is_null()
                || gui.hwndActive != window
            {
                return None;
            }
            Some(Self {
                window,
                field: gui.hwndFocus,
                pid,
            })
        }
    }
    fn paste(self, version: u32) -> bool {
        unsafe {
            if [VK_CONTROL, VK_MENU, VK_SHIFT, VK_LWIN, VK_RWIN]
                .iter()
                .any(|key| GetAsyncKeyState(*key as i32) < 0)
            {
                return false;
            }
            let key = |vk, flags| INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: vk,
                        dwFlags: flags,
                        ..Default::default()
                    },
                },
            };
            let events = [
                key(VK_CONTROL, 0),
                key(VK_V, 0),
                key(VK_V, KEYEVENTF_KEYUP),
                key(VK_CONTROL, KEYEVENTF_KEYUP),
            ];
            if version != 0
                && GetClipboardSequenceNumber() == version
                && Self::current() == Some(self)
            {
                return SendInput(
                    events.len() as u32,
                    events.as_ptr(),
                    size_of::<INPUT>() as i32,
                ) == events.len() as u32;
            }
            false
        }
    }
}

unsafe extern "system" fn proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    if msg == WM_CLOSE || (msg == WM_ACTIVATE && w as u16 == WA_INACTIVE as u16) {
        unsafe {
            ShowWindow(hwnd, SW_HIDE);
        }
        return 0;
    }
    if msg == WM_CTLCOLORSTATIC {
        unsafe {
            let bg = GetSysColor(COLOR_WINDOW);
            SetBkColor(w as HDC, bg);
            SetTextColor(
                w as HDC,
                if bg == 0xffffff {
                    colorref(panel::MUTED)
                } else {
                    GetSysColor(COLOR_WINDOWTEXT)
                },
            );
            return GetSysColorBrush(COLOR_WINDOW) as isize;
        }
    }
    if matches!(msg, WM_COMMAND | WM_DRAWITEM) && crate::app::history_message(hwnd, msg, w, l) {
        return 1;
    }
    unsafe { DefWindowProcW(hwnd, msg, w, l) }
}

#[derive(Default)]
pub struct Popup {
    pub hwnd: HWND,
    search: HWND,
    list: HWND,
    font: HFONT,
    detail_font: HFONT,
    icon_font: HFONT,
    note: HWND,
    scale: i32,
    tab: usize,
    origin: Option<Origin>,
    pending: Option<(Origin, u32, Instant)>,
    notice: HWND,
    items: Vec<Key>,
    files: Vec<files::Entry>,
    pressed: Option<Key>,
}

impl Popup {
    pub fn visible(&self) -> bool {
        !self.hwnd.is_null() && unsafe { IsWindowVisible(self.hwnd) != 0 }
    }
    pub fn close(&mut self) {
        self.cancel_feedback();
        if !self.hwnd.is_null() {
            unsafe {
                ShowWindow(self.hwnd, SW_HIDE);
                SetWindowTextW(self.search, w!(""));
                SendMessageW(self.list, LB_RESETCONTENT, 0, 0);
            }
        }
        self.items.clear();
        self.files.clear();
        self.origin = None;
        self.pressed = None;
    }
    fn cancel_feedback(&mut self) {
        self.pending = None;
        unsafe {
            if !self.hwnd.is_null() {
                KillTimer(self.hwnd, PASTE_TIMER);
                KillTimer(self.hwnd, NOTICE_TIMER);
            }
            if !self.notice.is_null() {
                DestroyWindow(self.notice);
                self.notice = null_mut();
            }
        }
    }

    // A short-lived, non-activating label. It contains no clipboard data.
    fn copy_notice(&mut self, version: u32) {
        unsafe {
            let mut frame = RECT::default();
            if GetWindowRect(self.hwnd, &mut frame) == 0 {
                return;
            }
            let text = if GetClipboardSequenceNumber() == version {
                w!("已复制，按 Ctrl + V 粘贴")
            } else {
                w!("剪贴板已变化，未粘贴")
            };
            let px = |n| n * self.scale / 96;
            const SS_CENTER: u32 = 0x0001;
            const SS_CENTERIMAGE: u32 = 0x0200;
            self.notice = CreateWindowExW(
                WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_TRANSPARENT,
                w!("STATIC"),
                text,
                WS_POPUP | WS_BORDER | SS_CENTER | SS_CENTERIMAGE,
                (frame.left + frame.right) / 2 - px(122),
                frame.bottom - px(55),
                px(244),
                px(40),
                null_mut(),
                null_mut(),
                GetModuleHandleW(null_mut()),
                null(),
            );
            if !self.notice.is_null() {
                SendMessageW(self.notice, WM_SETFONT, self.font as usize, 0);
                if SetTimer(self.hwnd, NOTICE_TIMER, 1400, None) != 0 {
                    ShowWindow(self.notice, SW_SHOWNOACTIVATE);
                } else {
                    self.cancel_feedback();
                }
            }
        }
    }
    fn init(&mut self, point: POINT) -> bool {
        unsafe {
            let instance = GetModuleHandleW(null_mut());
            let class = w!("JustNow.History.v1");
            let wc = WNDCLASSW {
                lpfnWndProc: Some(proc),
                lpszClassName: class,
                hInstance: instance,
                hCursor: LoadCursorW(null_mut(), IDC_ARROW),
                hbrBackground: GetSysColorBrush(COLOR_WINDOW),
                ..Default::default()
            };
            RegisterClassW(&wc);
            self.hwnd = CreateWindowExW(
                WS_EX_TOOLWINDOW | WS_EX_TOPMOST,
                class,
                w!("JustNow · 剪贴板历史"),
                WS_SYSMENU | WS_CAPTION | WS_POPUP | WS_CLIPCHILDREN,
                point.x,
                point.y,
                1,
                1,
                null_mut(),
                null_mut(),
                instance,
                null(),
            );
            if self.hwnd.is_null() {
                return false;
            }
            self.scale = GetDpiForWindow(self.hwnd).max(96) as i32;
            let px = |v: i32| v * self.scale / 96;
            let font = |size, family| {
                CreateFontW(
                    -px(size),
                    0,
                    0,
                    0,
                    400,
                    0,
                    0,
                    0,
                    DEFAULT_CHARSET as u32,
                    0,
                    0,
                    0,
                    0,
                    family,
                )
            };
            self.font = font(14, w!("Microsoft YaHei UI"));
            self.detail_font = font(12, w!("Microsoft YaHei UI"));
            self.icon_font = font(20, w!("Segoe MDL2 Assets"));
            let add = |class, label: &str, id: usize, rect: [i32; 4], style: u32| {
                let ctrl = CreateWindowExW(
                    0,
                    class,
                    wide(label).as_ptr(),
                    WS_CHILD | WS_VISIBLE | style,
                    px(rect[0]),
                    px(rect[1]),
                    px(rect[2]),
                    px(rect[3]),
                    self.hwnd,
                    id as HMENU,
                    instance,
                    null(),
                );
                SendMessageW(ctrl, WM_SETFONT, self.font as usize, 0);
                ctrl
            };
            self.search = add(
                w!("EDIT"),
                "",
                SEARCH,
                [14, 14, 420, 27],
                WS_BORDER | ES_AUTOHSCROLL as u32,
            );
            SendMessageW(self.search, EM_SETLIMITTEXT, 256, 0);
            let inset = px(8) as isize;
            SendMessageW(
                self.search,
                EM_SETMARGINS,
                (EC_LEFTMARGIN | EC_RIGHTMARGIN) as usize,
                inset | (inset << 16),
            );
            for (id, label, x) in [
                (CLIPS, "剪贴板", 14),
                (FILES, "最近文件", 155),
                (STARS, "收藏", 296),
            ] {
                add(
                    w!("BUTTON"),
                    label,
                    id,
                    [x, 50, 138, 30],
                    (BS_RADIOBUTTON | BS_PUSHLIKE) as u32,
                );
            }
            self.list = add(
                w!("LISTBOX"),
                "",
                LIST,
                [14, 88, 420, 300],
                WS_VSCROLL | LBS_OWNERDRAWFIXED as u32 | LBS_NOINTEGRALHEIGHT as u32,
            );
            SendMessageW(self.list, LB_SETITEMHEIGHT, 0, px(50) as isize);
            for (id, label, x, width) in [
                (STAR, "收藏", 14, 92),
                (REMOVE, "删除", 112, 76),
                (PAUSE, "暂停", 232, 98),
                (ERASE, "清空", 336, 98),
            ] {
                add(w!("BUTTON"), label, id, [x, 398, width, 30], 0);
            }
            self.note = add(w!("STATIC"), "", 20, [14, 438, 420, 24], 0);
            SendMessageW(self.note, WM_SETFONT, self.detail_font as usize, 0);
            !self.list.is_null() && !self.search.is_null()
        }
    }
    pub fn open(&mut self, r: &Recorder, origin: Option<Origin>) -> bool {
        self.cancel_feedback();
        unsafe {
            let mut pt = POINT::default();
            GetCursorPos(&mut pt);
            self.origin = origin;
            if self.hwnd.is_null() && !self.init(pt) {
                return false;
            }
            let mut area = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            if GetMonitorInfoW(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST), &mut area) == 0 {
                return false;
            }
            let a = area.rcWork;
            let (width, height) = (448 * self.scale / 96, 466 * self.scale / 96);
            let mut rect = RECT {
                left: 0,
                top: 0,
                right: width,
                bottom: height,
            };
            AdjustWindowRectExForDpi(
                &mut rect,
                WS_SYSMENU | WS_CAPTION | WS_POPUP,
                0,
                WS_EX_TOOLWINDOW | WS_EX_TOPMOST,
                self.scale as u32,
            );
            let (width, height) = (rect.right - rect.left, rect.bottom - rect.top);
            self.set_tab(CLIPS);
            self.pressed = None;
            self.files.clear();
            SetWindowTextW(self.search, w!(""));
            self.refresh(r);
            SetWindowPos(
                self.hwnd,
                HWND_TOPMOST,
                (pt.x - 60).min(a.right - width).max(a.left),
                (pt.y - 35).min(a.bottom - height).max(a.top),
                width,
                height,
                SWP_SHOWWINDOW,
            );
            SetForegroundWindow(self.hwnd);
            SetFocus(self.search);
            InvalidateRect(self.list, null(), 1);
            true
        }
    }
    pub fn set_files(&mut self, files: Vec<files::Entry>, r: &Recorder) {
        if !self.visible() {
            return;
        }
        self.files = files;
        if self.tab == FILES {
            self.refresh(r);
        }
    }
    fn set_tab(&mut self, tab: usize) {
        self.tab = tab;
        let cue = match tab {
            FILES => w!("搜索最近文件"),
            STARS => w!("搜索收藏"),
            _ => w!("搜索剪贴板历史"),
        };
        unsafe {
            SendMessageW(self.search, EM_SETCUEBANNER, 1, cue as isize);
        }
    }
    pub fn refresh(&mut self, r: &Recorder) {
        if self.hwnd.is_null() {
            return;
        }
        unsafe {
            let mut text = [0u16; 257];
            let n = GetWindowTextW(self.search, text.as_mut_ptr(), 257);
            let query = String::from_utf16_lossy(&text[..n as usize]).to_lowercase();
            self.items = if self.tab == FILES {
                self.files
                    .iter()
                    .filter(|f| f.path.to_string_lossy().to_lowercase().contains(&query))
                    .map(|f| Key::File(f.path.clone()))
                    .collect()
            } else {
                r.history
                    .rows
                    .iter()
                    .filter(|e| (self.tab != STARS || e.favorite) && e.value.matches(&query))
                    .map(|e| Key::Clip(e.id))
                    .collect()
            };
            SendMessageW(self.list, LB_RESETCONTENT, 0, 0);
            for n in 0..self.items.len() {
                SendMessageW(self.list, LB_ADDSTRING, 0, n as isize);
            }
            if !self.items.is_empty() {
                SendMessageW(self.list, LB_SETCURSEL, 0, 0);
            }
            for id in [CLIPS, FILES, STARS] {
                SendMessageW(
                    GetDlgItem(self.hwnd, id as i32),
                    BM_SETCHECK,
                    usize::from(self.tab == id),
                    0,
                );
            }
            self.update_star(r);
            EnableWindow(
                GetDlgItem(self.hwnd, ERASE as i32),
                (!r.history.rows.is_empty()) as i32,
            );
            for id in [STAR, REMOVE] {
                EnableWindow(
                    GetDlgItem(self.hwnd, id as i32),
                    (self.tab != FILES && !self.items.is_empty()) as i32,
                );
            }
            SetWindowTextW(
                GetDlgItem(self.hwnd, PAUSE as i32),
                if r.paused { w!("继续") } else { w!("暂停") },
            );
            let note = if self.items.is_empty() {
                if !query.is_empty() {
                    "没有匹配的内容"
                } else if self.tab == FILES {
                    "暂无最近文件"
                } else if self.tab == STARS {
                    "选中历史条目后点收藏"
                } else if r.paused {
                    "记录已暂停"
                } else {
                    "开启后新复制的内容会显示在这里"
                }
            } else if self.origin.is_some() {
                "↑↓ 选择     单击或回车粘贴     Esc 关闭"
            } else {
                "单击或回车复制     Ctrl + V 粘贴     Esc 关闭"
            };
            SetWindowTextW(self.note, wide(note).as_ptr());
            InvalidateRect(self.list, null(), 1);
        }
    }

    fn update_star(&self, r: &Recorder) {
        let favorite = matches!(self.selected(), Some(Key::Clip(id)) if r.history.get(id).is_some_and(|entry| entry.favorite));
        unsafe {
            SetWindowTextW(
                GetDlgItem(self.hwnd, STAR as i32),
                if favorite {
                    w!("取消收藏")
                } else {
                    w!("收藏")
                },
            );
        }
    }

    fn selected(&self) -> Option<Key> {
        self.items
            .get(unsafe { SendMessageW(self.list, LB_GETCURSEL, 0, 0) } as usize)
            .cloned()
    }

    pub fn command(&mut self, r: &mut Recorder, w: usize) -> bool {
        let id = w & 65535;
        match id {
            SEARCH if (w >> 16) as u32 == EN_CHANGE => {}
            CLIPS | FILES | STARS => self.set_tab(id),
            STAR | REMOVE => {
                if let Some(Key::Clip(k)) = self.selected() {
                    if id == STAR {
                        r.history.toggle(k);
                    } else {
                        r.history.delete(k);
                    }
                }
            }
            ERASE => {
                r.history.rows.clear();
                r.reset();
            }
            PAUSE => {
                r.paused = !r.paused;
                r.reset();
                if !r.save() {
                    crate::alert("无法保存暂停偏好，本次运行仍会生效。");
                }
            }
            _ => return false,
        }
        self.refresh(r);
        unsafe {
            SetFocus(self.search);
        }
        matches!(id, REMOVE | ERASE | PAUSE)
    }

    pub fn process(&mut self, msg: &MSG, r: &mut Recorder, owner: HWND) -> bool {
        if !self.hwnd.is_null() && msg.hwnd == self.hwnd && msg.message == WM_TIMER {
            match msg.wParam {
                PASTE_TIMER => {
                    unsafe {
                        KillTimer(self.hwnd, PASTE_TIMER);
                    }
                    if let Some((origin, version, start)) = self.pending.take()
                        && r.enabled
                        && !self.visible()
                        && (start.elapsed() > Duration::from_millis(250) || !origin.paste(version))
                    {
                        self.copy_notice(version);
                    }
                    return true;
                }
                NOTICE_TIMER => {
                    self.cancel_feedback();
                    return true;
                }
                _ => {}
            }
        }
        if !self.visible() || !r.enabled || unsafe { GetForegroundWindow() } != self.hwnd {
            return false;
        }
        if msg.message == WM_KEYDOWN {
            match msg.wParam as u16 {
                VK_ESCAPE => {
                    self.close();
                    return true;
                }
                VK_UP | VK_DOWN => {
                    unsafe {
                        let i = SendMessageW(self.list, LB_GETCURSEL, 0, 0);
                        let to = if msg.wParam == VK_UP as usize {
                            i - 1
                        } else {
                            i + 1
                        };
                        SendMessageW(
                            self.list,
                            LB_SETCURSEL,
                            to.max(0).min(self.items.len().saturating_sub(1) as isize) as usize,
                            0,
                        );
                        self.update_star(r);
                        // Synchronous owner drawing is skipped during this borrow.
                        InvalidateRect(self.list, null(), 0);
                    }
                    return true;
                }
                VK_RETURN => {}
                _ => return false,
            }
        } else if msg.hwnd == self.list && matches!(msg.message, WM_LBUTTONDOWN | WM_LBUTTONUP) {
            let pos = unsafe { SendMessageW(self.list, LB_ITEMFROMPOINT, 0, msg.lParam) } as usize;
            // LB_ITEMFROMPOINT reports the nearest item even below the last row.
            let mut bounds = RECT::default();
            let in_row = unsafe {
                SendMessageW(
                    self.list,
                    LB_GETITEMRECT,
                    pos & 65535,
                    (&mut bounds as *mut RECT) as isize,
                ) >= 0
                    && PtInRect(
                        &bounds,
                        POINT {
                            x: msg.lParam as i16 as i32,
                            y: (msg.lParam >> 16) as i16 as i32,
                        },
                    ) != 0
            };
            let row = self
                .items
                .get(pos & 65535)
                .cloned()
                .filter(|_| pos >> 16 == 0 && in_row);
            if msg.message == WM_LBUTTONDOWN {
                self.pressed = row;
                return false;
            }
            if row.is_none() || self.pressed.take() != row || self.selected() != row {
                return false;
            }
            unsafe {
                ReleaseCapture();
            }
        } else {
            return false;
        }
        let Some(selected) = self.selected() else {
            return true;
        };
        let payload = match selected {
            Key::Clip(id) => r.history.get(id).map(|e| e.value.clone()),
            Key::File(path) => Some(Payload::File(path)),
        };
        if let Some(version) = payload.and_then(|value| r.copy(owner, &value)) {
            let origin = self.origin;
            self.close();
            // Allow focus to return after SW_HIDE. Never force the old app
            // into the foreground or retry a paste that might have succeeded.
            if let Some(origin) = origin
                && unsafe { SetTimer(self.hwnd, PASTE_TIMER, 25, None) } != 0
            {
                self.pending = Some((origin, version, Instant::now()));
            } else {
                self.copy_notice(version);
            }
        } else {
            unsafe {
                SetWindowTextW(self.note, w!("复制失败，请检查文件或稍后重试"));
            }
        }
        true
    }

    pub fn draw(&self, r: &Recorder, item: &DRAWITEMSTRUCT) {
        let Some(key) = self.items.get(item.itemID as usize) else {
            return;
        };
        let (payload, sub, favorite) = match key {
            Key::Clip(id) => {
                let Some(e) = r.history.get(*id) else {
                    return;
                };
                let age = files::age(e.when.elapsed());
                let detail = match &e.value {
                    Payload::Image { .. } => age,
                    _ => format!("{}   {}", e.value.kind(), age),
                };
                (&e.value, detail, e.favorite)
            }
            Key::File(path) => (
                &Payload::File(path.clone()),
                path.parent()
                    .and_then(|p| p.file_name())
                    .map(|s| s.to_string_lossy().into_owned())
                    .unwrap_or_else(|| "文件".into()),
                false,
            ),
        };
        let active = item.itemState & ODS_SELECTED != 0;
        let px = |n| n * self.scale / 96;
        let a = item.rcItem;
        let dc = item.hDC;
        unsafe {
            let window = GetSysColor(COLOR_WINDOW);
            let ink = GetSysColor(COLOR_WINDOWTEXT);
            let (bg, title, detail) = if window == 0xffffff && ink == 0 {
                (
                    if active {
                        colorref(panel::SELECTED)
                    } else {
                        window
                    },
                    colorref(panel::INK),
                    colorref(panel::MUTED),
                )
            } else if active {
                let text = GetSysColor(COLOR_HIGHLIGHTTEXT);
                (GetSysColor(COLOR_HIGHLIGHT), text, text)
            } else {
                (window, ink, ink)
            };
            let brush = CreateSolidBrush(bg);
            FillRect(dc, &a, brush);
            DeleteObject(brush);
            let saved = SaveDC(dc);
            SetBkMode(dc, TRANSPARENT as i32);
            let text = |s: &str, rect: [i32; 4], font, color, alignment| {
                let mut buf = wide(s);
                let [x, y, w, h] = rect;
                let mut rect = RECT {
                    left: a.left + px(x),
                    right: (a.left + px(x + w)).min(a.right),
                    top: a.top + px(y),
                    bottom: a.top + px(y + h),
                };
                SelectObject(dc, font);
                SetTextColor(dc, color);
                DrawTextW(
                    dc,
                    buf.as_mut_ptr(),
                    -1,
                    &mut rect,
                    alignment | DT_NOPREFIX | DT_SINGLELINE | DT_END_ELLIPSIS | DT_VCENTER,
                );
            };
            if let Payload::Image {
                width,
                height,
                bgra,
            } = payload
            {
                let k = (px(46) as f64 / *width as f64).min(px(36) as f64 / *height as f64);
                let (w, h) = (
                    (k * *width as f64).round() as i32,
                    (k * *height as f64).round() as i32,
                );
                SetStretchBltMode(dc, HALFTONE);
                StretchDIBits(
                    dc,
                    a.left + px(31) - w / 2,
                    a.top + px(25) - h / 2,
                    w.max(1),
                    h.max(1),
                    0,
                    0,
                    *width as i32,
                    *height as i32,
                    bgra.as_ptr().cast(),
                    &clip::dib(*width as i32, *height as i32),
                    DIB_RGB_COLORS,
                    SRCCOPY,
                );
            } else {
                let symbol = match payload {
                    Payload::File(path) => panel::file_glyph(
                        &path
                            .extension()
                            .unwrap_or_default()
                            .to_string_lossy()
                            .to_ascii_lowercase(),
                    ),
                    Payload::Text(_) if payload.kind() == "链接" => "\u{e71b}",
                    _ => "\u{e8e4}",
                };
                text(symbol, [8, 0, 46, 50], self.icon_font, detail, DT_CENTER);
            }
            text(
                &payload.label(),
                [64, 3, if favorite { 295 } else { 324 }, 22],
                self.font,
                title,
                DT_LEFT,
            );
            text(&sub, [64, 24, 324, 20], self.detail_font, detail, DT_LEFT);
            if favorite {
                text("★", [361, 0, 28, 50], self.font, detail, DT_CENTER);
            }
            RestoreDC(dc, saved);
        }
    }
}

impl Drop for Popup {
    fn drop(&mut self) {
        self.cancel_feedback();
        unsafe {
            if !self.hwnd.is_null() {
                DestroyWindow(self.hwnd);
            }
            for font in [self.font, self.detail_font, self.icon_font] {
                if !font.is_null() {
                    DeleteObject(font);
                }
            }
        }
    }
}
