//! The history popup takes keyboard focus only after an explicit invocation.
//! It has its own window, separate from the non-activating dialog companion.
pub(crate) use crate::history_paste::Origin;
use crate::history_paste::Pending;
use crate::history_row::{Hit, Key};
use crate::{app::wide, clip, files, history::Payload, history_win::Recorder, panel};
use std::ptr::{null, null_mut};
use windows_sys::{
    Win32::{
        Foundation::*,
        Graphics::{Dwm::*, Gdi::*},
        System::{DataExchange::GetClipboardSequenceNumber, LibraryLoader::GetModuleHandleW},
        UI::{
            Controls::{
                DRAWITEMSTRUCT, EM_SETCUEBANNER, EM_SETLIMITTEXT, ODS_HOTLIGHT, ODS_SELECTED,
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
const MORE: usize = 23;
const CLOSE: usize = 24;
const CONTEXT: usize = 25;
const LENS: usize = 26;
const WIDTH: i32 = 384;
const LIST_TOP: i32 = 82;
const ROW: i32 = 46;
const PASTE_TIMER: usize = 21;
const NOTICE_TIMER: usize = 22;

unsafe extern "system" fn proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    if msg == WM_CLOSE || (msg == WM_ACTIVATE && w as u16 == WA_INACTIVE as u16) {
        unsafe {
            ShowWindow(hwnd, SW_HIDE);
        }
        return 0;
    }
    if matches!(msg, WM_CTLCOLORSTATIC | WM_CTLCOLOREDIT) {
        unsafe {
            let bg = GetSysColor(COLOR_WINDOW);
            SetBkColor(w as HDC, bg);
            SetTextColor(
                w as HDC,
                if bg == 0xffffff && msg == WM_CTLCOLORSTATIC {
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
    pending: Option<Pending>,
    anchor: POINT,
    work: RECT,
    notice: HWND,
    items: Vec<Key>,
    files: Vec<files::Entry>,
    pressed: Option<Hit>,
}

impl Popup {
    pub fn visible(&self) -> bool {
        !self.hwnd.is_null() && unsafe { IsWindowVisible(self.hwnd) != 0 }
    }
    pub fn close(&mut self) {
        self.cancel_feedback();
        if !self.hwnd.is_null() {
            unsafe {
                if GetCapture() == self.list {
                    ReleaseCapture();
                }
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
            let text = if version != 0 && GetClipboardSequenceNumber() == version {
                w!("已复制，按 Ctrl + V 粘贴")
            } else {
                w!("剪贴板已变化，未粘贴")
            };
            self.notice_text(text);
        }
    }

    fn notice_text(&mut self, text: *const u16) {
        unsafe {
            let mut frame = RECT::default();
            if GetWindowRect(self.hwnd, &mut frame) == 0 {
                return;
            }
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
                style: CS_DROPSHADOW,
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
                WS_POPUP | WS_CLIPCHILDREN,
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
            let corners = DWMWCP_ROUND;
            DwmSetWindowAttribute(
                self.hwnd,
                DWMWA_WINDOW_CORNER_PREFERENCE as u32,
                (&corners as *const i32).cast(),
                size_of::<i32>() as u32,
            );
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
            self.icon_font = font(17, w!("Segoe MDL2 Assets"));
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
            const SS_OWNERDRAW: u32 = 13;
            const SS_CENTER_IMAGE: u32 = 0x201;
            add(w!("STATIC"), "", LENS, [10, 8, 32, 32], SS_OWNERDRAW);
            self.search = add(
                w!("EDIT"),
                "",
                SEARCH,
                [46, 14, 252, 23],
                ES_AUTOHSCROLL as u32,
            );
            SendMessageW(self.search, EM_SETLIMITTEXT, 256, 0);
            for (id, label, x, width) in [
                (CLIPS, "剪贴板", 10, 70),
                (FILES, "最近文件", 82, 84),
                (STARS, "收藏", 168, 56),
            ] {
                add(
                    w!("BUTTON"),
                    label,
                    id,
                    [x, 44, width, 32],
                    BS_OWNERDRAW as u32,
                );
            }
            add(
                w!("BUTTON"),
                "更多",
                MORE,
                [306, 8, 34, 32],
                BS_OWNERDRAW as u32,
            );
            add(
                w!("BUTTON"),
                "关闭",
                CLOSE,
                [342, 8, 32, 32],
                BS_OWNERDRAW as u32,
            );
            self.list = add(
                w!("LISTBOX"),
                "",
                LIST,
                [9, LIST_TOP, WIDTH - 18, ROW],
                WS_VSCROLL | LBS_OWNERDRAWFIXED as u32 | LBS_NOINTEGRALHEIGHT as u32,
            );
            SendMessageW(self.list, LB_SETITEMHEIGHT, 0, px(ROW) as isize);
            self.note = add(
                w!("STATIC"),
                "",
                20,
                [9, LIST_TOP, WIDTH - 18, ROW],
                SS_CENTER_IMAGE,
            );
            SendMessageW(self.note, WM_SETFONT, self.detail_font as usize, 0);
            !self.list.is_null() && !self.search.is_null() && !self.note.is_null()
        }
    }

    // Use integral rows at the monitor's actual DPI. A single copy shouldn't
    // leave an entire screenful of blank controls below it.
    fn layout(&self) {
        let px = |n| n * self.scale / 96;
        let work = self.work;
        let max_rows = ((work.bottom - work.top - px(LIST_TOP + 10)) / px(ROW)).clamp(1, 6);
        let rows = (self.items.len() as i32).clamp(1, max_rows);
        let height = px(LIST_TOP + 10) + rows * px(ROW);
        let width = px(WIDTH);
        let x = self.anchor.x.min(work.right - width).max(work.left);
        let y = self.anchor.y.min(work.bottom - height).max(work.top);
        unsafe {
            let flags = SWP_NOACTIVATE | SWP_NOZORDER;
            SetWindowPos(self.hwnd, null_mut(), x, y, width, height, flags);
            let (show, hide) = if self.items.is_empty() {
                (self.note, self.list)
            } else {
                (self.list, self.note)
            };
            ShowWindow(hide, SW_HIDE);
            SetWindowPos(
                show,
                null_mut(),
                px(9),
                px(LIST_TOP),
                px(WIDTH - 18),
                rows * px(ROW),
                flags | SWP_SHOWWINDOW,
            );
            // Owner-draw messages sent synchronously while changing a list
            // can re-enter the application. Paint the settled state afterwards.
            RedrawWindow(
                self.hwnd,
                null(),
                null_mut(),
                RDW_INVALIDATE | RDW_ALLCHILDREN,
            );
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
            self.work = area.rcWork;
            self.anchor = POINT {
                x: pt.x - 54 * self.scale / 96,
                y: pt.y - 24 * self.scale / 96,
            };
            self.set_tab(CLIPS);
            self.pressed = None;
            self.files.clear();
            SetWindowTextW(self.search, w!(""));
            self.refresh(r);
            ShowWindow(self.hwnd, SW_SHOW);
            SetForegroundWindow(self.hwnd);
            SetFocus(self.search);
            RedrawWindow(
                self.hwnd,
                null(),
                null_mut(),
                RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_ERASE,
            );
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
            _ => w!("搜索"),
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
            self.pressed = None;
            if self.items.is_empty() {
                let note = if !query.is_empty() {
                    "没有匹配的内容"
                } else if self.tab == FILES {
                    "暂无最近文件"
                } else if self.tab == STARS {
                    "暂无收藏"
                } else if r.paused {
                    "记录已暂停"
                } else {
                    "复制后会显示在这里"
                };
                SetWindowTextW(self.note, wide(note).as_ptr());
            }
        }
        self.layout();
    }

    fn menu(&self, r: &Recorder, at_cursor: bool) -> usize {
        unsafe {
            let menu = CreatePopupMenu();
            if menu.is_null() {
                return 0;
            }
            if let Some(Key::Clip(id)) = self.selected()
                && let Some(entry) = r.history.get(id)
            {
                AppendMenuW(
                    menu,
                    MF_STRING,
                    STAR,
                    if entry.favorite {
                        w!("取消收藏")
                    } else {
                        w!("收藏")
                    },
                );
                AppendMenuW(menu, MF_STRING, REMOVE, w!("删除"));
                AppendMenuW(menu, MF_SEPARATOR, 0, null());
            }
            AppendMenuW(
                menu,
                MF_STRING,
                PAUSE,
                if r.paused {
                    w!("继续记录")
                } else {
                    w!("暂停记录")
                },
            );
            if !r.history.rows.is_empty() {
                let confirm = CreatePopupMenu();
                if !confirm.is_null() {
                    AppendMenuW(confirm, MF_STRING, ERASE, w!("确认清空历史和收藏"));
                    AppendMenuW(menu, MF_POPUP, confirm as usize, w!("清空"));
                }
            }
            let mut pt = POINT::default();
            let mut flags = TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY;
            if at_cursor {
                GetCursorPos(&mut pt);
            } else {
                let mut rect = RECT::default();
                GetWindowRect(GetDlgItem(self.hwnd, MORE as i32), &mut rect);
                pt = POINT {
                    x: rect.right,
                    y: rect.bottom,
                };
                flags |= TPM_RIGHTALIGN;
            }
            let cmd = TrackPopupMenu(menu, flags, pt.x, pt.y, 0, self.hwnd, null()) as usize;
            DestroyMenu(menu);
            cmd
        }
    }

    fn toggle_favorite(&mut self, r: &mut Recorder, id: u64) {
        r.history.toggle(id);
        // In the history tab keep the current selection, scroll and search.
        // In Favorites only remove this item and select its nearest neighbor.
        if self.tab == STARS
            && let Some(index) = self.items.iter().position(|k| *k == Key::Clip(id))
        {
            self.items.remove(index);
            unsafe {
                SendMessageW(self.list, LB_DELETESTRING, index, 0);
                if self.items.is_empty() {
                    SetWindowTextW(self.note, w!("暂无收藏"));
                } else {
                    SendMessageW(self.list, LB_SETCURSEL, index.min(self.items.len() - 1), 0);
                }
            }
            self.layout();
        }
        unsafe {
            InvalidateRect(self.list, null(), 0);
        }
    }

    fn selected(&self) -> Option<Key> {
        self.items
            .get(unsafe { SendMessageW(self.list, LB_GETCURSEL, 0, 0) } as usize)
            .cloned()
    }

    pub fn command(&mut self, r: &mut Recorder, w: usize) -> bool {
        let mut id = w & 65535;
        if matches!(id, MORE | CONTEXT) {
            id = self.menu(r, id == CONTEXT);
            if !self.visible() {
                return false;
            }
            if id == 0 {
                unsafe {
                    SetFocus(self.search);
                    RedrawWindow(
                        self.hwnd,
                        null(),
                        null_mut(),
                        RDW_INVALIDATE | RDW_ALLCHILDREN,
                    );
                }
                return false;
            }
        }
        match id {
            CLOSE => {
                self.close();
                return false;
            }
            SEARCH if (w >> 16) as u32 == EN_CHANGE => {}
            CLIPS | FILES | STARS => self.set_tab(id),
            STAR | REMOVE => {
                if let Some(Key::Clip(k)) = self.selected() {
                    if id == STAR {
                        self.toggle_favorite(r, k);
                        unsafe {
                            SetFocus(self.search);
                        }
                        return false;
                    }
                    r.history.delete(k);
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
                    let Some(pending) = self.pending.as_ref() else {
                        return true;
                    };
                    if !r.enabled || self.visible() {
                        self.cancel_feedback();
                    } else if let Some(sent) = pending.poll(self.hwnd, owner) {
                        let version = pending.version();
                        self.cancel_feedback();
                        if !sent {
                            self.copy_notice(version);
                        }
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
                        // Synchronous owner drawing is skipped during this borrow.
                        InvalidateRect(self.list, null(), 0);
                    }
                    return true;
                }
                VK_RETURN => {}
                _ => return false,
            }
        } else if msg.hwnd == self.list
            && matches!(
                msg.message,
                WM_LBUTTONDOWN | WM_LBUTTONUP | WM_RBUTTONDOWN | WM_RBUTTONUP
            )
        {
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
            if msg.message == WM_RBUTTONUP {
                if row.is_some() {
                    unsafe {
                        SendMessageW(self.list, LB_SETCURSEL, pos & 65535, 0);
                        InvalidateRect(self.list, null(), 0);
                        PostMessageW(self.hwnd, WM_COMMAND, CONTEXT, 0);
                    }
                }
                return true;
            }
            if msg.message == WM_RBUTTONDOWN {
                return true;
            }
            let hit = row
                .as_ref()
                .map(|key| key.hit(msg.lParam as i16 as i32, bounds.right, self.scale));
            if msg.message == WM_LBUTTONDOWN {
                self.pressed = hit;
                if self.pressed.is_some() {
                    unsafe {
                        SetCapture(self.list);
                        SendMessageW(self.list, LB_SETCURSEL, pos & 65535, 0);
                        InvalidateRect(self.list, null(), 0);
                    }
                }
                return true;
            }
            let pressed = self.pressed.take();
            if unsafe { GetCapture() } != self.list {
                return true;
            }
            unsafe {
                ReleaseCapture();
            }
            if hit.is_none() || pressed != hit || self.selected() != row {
                return true;
            }
            if let Some(Hit::Favorite(id)) = hit {
                self.toggle_favorite(r, id);
                return true;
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
            let origin = self
                .origin
                .filter(|o| version != 0 && o.hand_back(self.hwnd));
            self.close();
            if let Some(origin) = origin
                && unsafe { SetTimer(self.hwnd, PASTE_TIMER, 16, None) } != 0
            {
                self.pending = Some(Pending::new(origin, version));
            } else {
                self.copy_notice(version);
            }
        } else {
            self.show_error();
        }
        true
    }

    fn show_error(&mut self) {
        self.cancel_feedback();
        self.notice_text(w!("复制失败，请稍后重试"));
    }

    pub fn draw(&self, r: &Recorder, item: &DRAWITEMSTRUCT) {
        let dc = item.hDC;
        let a = item.rcItem;
        let px = |n| n * self.scale / 96;
        let id = item.CtlID as usize;
        let active = item.itemState & ODS_SELECTED != 0;
        unsafe {
            let saved = SaveDC(dc);
            if saved == 0 {
                return;
            }
            let paper = GetSysColor(COLOR_WINDOW);
            let ink = GetSysColor(COLOR_WINDOWTEXT);
            let normal = paper == 0xffffff && ink == 0;
            let title = if normal { colorref(panel::INK) } else { ink };
            let subdued = if normal { colorref(panel::MUTED) } else { ink };
            let accent = if normal {
                colorref(0x1466b5)
            } else {
                GetSysColor(COLOR_HIGHLIGHT)
            };
            let selected = if normal {
                colorref(panel::SELECTED)
            } else {
                GetSysColor(COLOR_HIGHLIGHT)
            };
            FillRect(dc, &a, GetSysColorBrush(COLOR_WINDOW));
            SetBkMode(dc, TRANSPARENT as i32);
            SelectObject(dc, GetStockObject(DC_BRUSH));
            SelectObject(dc, GetStockObject(NULL_PEN));
            let rounded = |rect: RECT, radius, fill| {
                SetDCBrushColor(dc, fill);
                RoundRect(
                    dc,
                    rect.left,
                    rect.top,
                    rect.right,
                    rect.bottom,
                    px(radius * 2),
                    px(radius * 2),
                );
            };
            let text = |s: &str, left, right, font, color, align| {
                let mut rect = RECT { left, right, ..a };
                SelectObject(dc, font);
                SetTextColor(dc, color);
                DrawTextW(
                    dc,
                    wide(s).as_ptr(),
                    -1,
                    &mut rect,
                    align | DT_NOPREFIX | DT_SINGLELINE | DT_END_ELLIPSIS | DT_VCENTER,
                );
            };
            if id != LIST {
                let (label, font) = match id {
                    CLIPS => ("剪贴板", self.font),
                    FILES => ("最近文件", self.font),
                    STARS => ("收藏", self.font),
                    MORE if r.paused => ("\u{e769}", self.icon_font),
                    MORE => ("\u{e712}", self.icon_font),
                    CLOSE => ("\u{e711}", self.icon_font),
                    _ => ("\u{e721}", self.icon_font),
                };
                if normal && (active || item.itemState & ODS_HOTLIGHT != 0) {
                    rounded(a, 7, colorref(0xf1f3f6));
                }
                let foreground = if id == self.tab || (id == MORE && r.paused) {
                    accent
                } else {
                    subdued
                };
                text(label, a.left, a.right, font, foreground, DT_CENTER);
                if id == self.tab {
                    let center = (a.left + a.right) / 2;
                    rounded(
                        RECT {
                            left: center - px(11),
                            right: center + px(11),
                            top: a.bottom - px(3),
                            bottom: a.bottom,
                        },
                        2,
                        accent,
                    );
                }
            } else if let Some(key) = self.items.get(item.itemID as usize) {
                let data = match key {
                    Key::Clip(id) => r
                        .history
                        .get(*id)
                        .map(|e| (e.value.clone(), files::age(e.when.elapsed()), e.favorite)),
                    Key::File(path) => Some((
                        Payload::File(path.clone()),
                        path.parent()
                            .and_then(|p| p.file_name())
                            .map(|s| s.to_string_lossy().into_owned())
                            .unwrap_or_default(),
                        false,
                    )),
                };
                if let Some((payload, detail, favorite)) = data {
                    let contrasting = active && !normal;
                    let fg = if contrasting {
                        GetSysColor(COLOR_HIGHLIGHTTEXT)
                    } else {
                        title
                    };
                    let muted = if contrasting { fg } else { subdued };
                    if active {
                        rounded(
                            RECT {
                                top: a.top + px(1),
                                bottom: a.bottom - px(1),
                                ..a
                            },
                            8,
                            selected,
                        );
                    }
                    if let Payload::Image {
                        width,
                        height,
                        bgra,
                    } = &payload
                    {
                        let k = (px(34) as f64 / *width as f64).min(px(30) as f64 / *height as f64);
                        let (w, h) = (
                            ((k * *width as f64).round() as i32).max(1),
                            ((k * *height as f64).round() as i32).max(1),
                        );
                        SetStretchBltMode(dc, HALFTONE);
                        StretchDIBits(
                            dc,
                            a.left + px(26) - w / 2,
                            (a.top + a.bottom - h) / 2,
                            w,
                            h,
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
                        let symbol = match &payload {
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
                        if normal {
                            rounded(
                                RECT {
                                    left: a.left + px(11),
                                    right: a.left + px(41),
                                    top: a.top + px(8),
                                    bottom: a.top + px(38),
                                },
                                7,
                                if active { paper } else { colorref(0xf2f4f7) },
                            );
                        }
                        text(
                            symbol,
                            a.left + px(8),
                            a.left + px(44),
                            self.icon_font,
                            if normal && active { accent } else { muted },
                            DT_CENTER,
                        );
                    }
                    let star = key.star(a.right, self.scale);
                    let right = star
                        .as_ref()
                        .map_or(a.right - px(13), |bounds| bounds.start - px(3));
                    let end = right - px(76);
                    text(
                        &payload.label(),
                        a.left + px(52),
                        end,
                        self.font,
                        fg,
                        DT_LEFT,
                    );
                    if let Some(bounds) = star {
                        text(
                            if favorite { "\u{e735}" } else { "\u{e734}" },
                            bounds.start,
                            bounds.end,
                            self.icon_font,
                            if favorite && normal {
                                colorref(0xb57308)
                            } else {
                                muted
                            },
                            DT_CENTER,
                        );
                    }
                    text(&detail, end, right, self.detail_font, muted, DT_RIGHT);
                }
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
