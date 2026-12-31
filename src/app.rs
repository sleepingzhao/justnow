use crate::{clip, demo, dialog, file_icons, files, history_win, history_window, panel, tray};
use dialog::{Dialog, Place, Surface};
use panel::{Canvas, Content, Hit};
use std::{
    cell::RefCell,
    ffi::{OsString, c_void},
    os::windows::ffi::OsStringExt,
    path::PathBuf,
    ptr::{null, null_mut},
    sync::{
        atomic::{AtomicPtr, Ordering},
        mpsc,
    },
    time::{Duration, Instant},
};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    System::{Com::*, LibraryLoader::*, Threading::*},
    UI::{
        Accessibility::*, Controls::WM_MOUSELEAVE, HiDpi::*, Input::KeyboardAndMouse::*, Shell::*,
        WindowsAndMessaging::*,
    },
};

const CHECK: u32 = WM_APP + 1;
pub(crate) const TRAY: u32 = WM_APP + 2;
const DONE: u32 = WM_APP + 3;
const DEMO: u32 = WM_APP + 4;
const TRACK: usize = 1;
const TRAY_RETRY: usize = 2;
const DEMO_START: usize = 3;
static WINDOW: AtomicPtr<c_void> = AtomicPtr::new(null_mut());
thread_local! {
    static APP:RefCell<Option<App>>=const{RefCell::new(None)};
}

pub fn wide(v: &str) -> Vec<u16> {
    v.encode_utf16().chain([0]).collect()
}

enum Response {
    Recent(u64, Vec<files::Entry>),
    Files(u64, Vec<files::Entry>),
    Icons(file_icons::Batch),
    Saved(u64, std::io::Result<PathBuf>),
}
struct App {
    hwnd: HWND,
    target: Option<Dialog>,
    seen: HWND,
    folded: Vec<Dialog>,
    retries: u8,
    demo_retries: u8,
    paused: bool,
    place: Option<Place>,
    canvas: Option<Canvas>,
    view: Content,
    source: Option<PathBuf>,
    last_scan: Instant,
    down: Option<(Hit, Option<PathBuf>, Option<u32>)>,
    generation: u64,
    sender: mpsc::Sender<Response>,
    receiver: mpsc::Receiver<Response>,
    taskbar: u32,
    tray_attempts: u8,
    history: history_win::Recorder,
    popup: history_window::Popup,
    history_scan: u64,
}

fn wake(msg: u32) {
    let hwnd = WINDOW.load(Ordering::Relaxed);
    if !hwnd.is_null() {
        unsafe {
            PostMessageW(hwnd, msg, 0, 0);
        }
    }
}

pub(crate) fn dialog_changed() {
    wake(CHECK);
}

pub(crate) fn window_process(hwnd: HWND) -> Option<(u32, PathBuf)> {
    unsafe {
        let mut pid = 0;
        if GetWindowThreadProcessId(hwnd, &mut pid) == 0 || pid == 0 {
            return None;
        }
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if handle.is_null() {
            return None;
        }
        let mut buf = [0u16; 2048];
        let mut n = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(handle, 0, buf.as_mut_ptr(), &mut n) != 0;
        CloseHandle(handle);
        ok.then(|| (pid, PathBuf::from(OsString::from_wide(&buf[..n as usize]))))
    }
}

unsafe extern "system" fn changed(
    _: HWINEVENTHOOK,
    _: u32,
    _: HWND,
    _: i32,
    _: i32,
    _: u32,
    _: u32,
) {
    dialog_changed();
}

fn invalidate(hwnd: HWND) {
    unsafe {
        InvalidateRect(hwnd, null(), 0);
    }
}

impl App {
    fn new(hwnd: HWND, source: Option<PathBuf>, confirm: bool) -> Self {
        let (sender, receiver) = mpsc::channel();
        Self {
            hwnd,
            source,
            sender,
            receiver,
            seen: null_mut(),
            folded: Vec::new(),
            retries: 0,
            demo_retries: 0,
            paused: false,
            target: None,
            place: None,
            canvas: None,
            down: None,
            generation: 0,
            last_scan: Instant::now(),
            view: Content {
                confirm,
                ..Default::default()
            },
            tray_attempts: 0,
            history: history_win::Recorder::load(),
            popup: history_window::Popup::default(),
            history_scan: 0,
            taskbar: unsafe { RegisterWindowMessageW(wide("TaskbarCreated").as_ptr()) },
        }
    }
    fn scan(&mut self) {
        if self.view.scanning {
            return;
        }
        self.last_scan = Instant::now();
        self.view.scanning = true;
        let tx = self.sender.clone();
        let source = self.source.clone();
        let id = self.generation;
        std::thread::spawn(move || {
            let entries = files::scan(source.as_deref());
            let _ = tx.send(Response::Files(id, entries));
            wake(DONE);
        });
    }
    fn load_icons(&mut self) {
        let missing = self
            .view
            .icons
            .request(self.view.files.iter().map(files::Entry::ext));
        if missing.is_empty() {
            return;
        }
        let tx = self.sender.clone();
        std::thread::spawn(move || {
            let _ = tx.send(Response::Icons(file_icons::load(missing)));
            wake(DONE);
        });
    }
    fn hide(&mut self) {
        if self.target.take().is_none() {
            return;
        }
        self.generation += 1;
        self.place = None;
        self.canvas = None;
        self.view.image = None;
        self.view.files.clear();
        self.view.hover = None;
        self.view.busy = false;
        self.down = None;
        self.history.sync(self.hwnd, false);
        unsafe {
            ShowWindow(self.hwnd, SW_HIDE);
        }
    }
    fn panel_active(&self) -> bool {
        self.place
            .is_some_and(|p| matches!(p.surface, Surface::Panel(_)))
    }

    fn fold(&mut self, compact: bool) {
        let Some(target) = self.target else { return };
        if unsafe { GetForegroundWindow() } != target.hwnd || !target.alive() {
            return;
        }
        self.folded.retain(|t| *t != target);
        if compact {
            self.folded.push(target);
        }
        // Cancel any outstanding image selection and detach the clipboard listener.
        // The native dialog, including its filename and current folder, is untouched.
        self.hide();
        self.check(true);
    }

    fn sync_recording(&mut self) {
        if !self.history.sync(self.hwnd, self.panel_active()) && self.history.enabled {
            self.history.paused = true;
            alert("无法监听剪贴板，记录已暂停。请重新启用。");
        }
        self.view.past = self
            .history
            .history
            .rows
            .iter()
            .filter_map(|entry| {
                if let crate::history::Payload::Image {
                    width,
                    height,
                    bgra,
                } = &entry.value
                {
                    Some((
                        entry.id,
                        clip::preview_pixels(*width, *height, bgra),
                        entry.when,
                    ))
                } else {
                    None
                }
            })
            .take(5)
            .collect();
        self.view.offset = 0;
        self.down = None;
        self.view.hover = None;
        invalidate(self.hwnd);
    }
    fn history_action(&mut self, command: u32, origin: Option<history_window::Origin>) {
        let r = &mut self.history;
        if command != tray::ENABLE && !r.enabled {
            return;
        }
        match command {
            tray::ENABLE => {
                if !r.enabled
                    && unsafe {
                        MessageBoxW(self.hwnd,
                    wide("开启后会在后台读取新复制的文本、图片和单个文件，可能包含敏感信息。最多 50 条，仅保留在本机内存，退出或关闭记录后清空历史和收藏。是否开启？").as_ptr(),
                    wide("JustNow · 剪贴板历史").as_ptr(),MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2)
                    } != IDYES
                {
                    return;
                }
                r.enabled = !r.enabled;
                r.paused = false;
                if !r.enabled {
                    self.popup.close();
                    r.history.rows.clear();
                }
                if !r.bind(self.hwnd, r.key) {
                    alert("快捷键已被占用，请在托盘菜单中修改。");
                }
            }
            tray::HISTORY => {
                if self.popup.visible() {
                    self.popup.close();
                    return;
                }
                if !self.popup.open(r, origin) {
                    alert("无法创建剪贴板历史窗口。");
                    return;
                }
                let tx = self.sender.clone();
                let source = self.source.clone();
                self.history_scan += 1;
                let id = self.history_scan;
                std::thread::spawn(move || {
                    let _ = tx.send(Response::Recent(id, files::scan(source.as_deref())));
                    wake(DONE);
                });
                return;
            }
            tray::STOP_RECORD => r.paused = !r.paused,
            tray::CLEAR => r.history.rows.clear(),
            tray::EXCLUDE => {
                if let Some(name) = history_win::choose_exclusion(self.hwnd)
                    && !r.excluded.contains(&name)
                {
                    r.excluded.push(name);
                }
            }
            n if n >= tray::ALLOW => {
                let i = (n - tray::ALLOW) as usize;
                if i < r.excluded.len() {
                    r.excluded.remove(i);
                }
            }
            n if (tray::SHORTCUT..tray::SHORTCUT + 26).contains(&n) => {
                let key = (b'A' + (n - tray::SHORTCUT) as u8) as char;
                if !r.bind(self.hwnd, key) {
                    alert("快捷键已被占用，请换一个字母。");
                }
            }
            _ => return,
        }
        r.reset();
        if !r.save() {
            alert("更改仅对本次运行有效，无法保存剪贴板偏好设置。");
        }
        if self.popup.visible() {
            self.popup.refresh(r);
        }
        self.sync_recording();
    }

    fn start_demo(&mut self) {
        demo::show();
        if demo::waiting() {
            // Limit startup polling to eight seconds. A later return to
            // this chooser also goes through the normal foreground hook.
            self.demo_retries = 200;
            unsafe {
                SetTimer(self.hwnd, DEMO_START, 40, None);
            }
        }
    }

    fn check(&mut self, changed: bool) {
        let fg = unsafe { GetForegroundWindow() };

        if fg != self.seen {
            self.seen = fg;
            // A different foreground window should hide, not forget, a folded dialog.
            self.folded.retain(|t| t.alive());
            self.hide();
        }
        demo::attach(fg);
        if (self.paused && !demo::is_chooser(fg))
            || fg.is_null()
            || fg == self.hwnd
            || unsafe { IsIconic(fg) != 0 || (self.target.is_some() && IsWindowVisible(fg) == 0) }
        {
            self.hide();
            unsafe {
                KillTimer(self.hwnd, TRACK);
            }
            return;
        }
        if self.target.is_none() {
            if changed {
                // Foreground can arrive well before #32770 finishes creating its children.
                self.retries = 21;
            }
            if let Some(target) = Dialog::detect(fg) {
                self.generation += 1;
                self.target = Some(target);
                self.view.offset = 0;
                self.view.message = None;
                unsafe {
                    SetTimer(self.hwnd, TRACK, 50, None);
                }
                if !self.folded.contains(&target) {
                    self.scan();
                    self.history.sync(self.hwnd, true);
                    self.view.image = clip::preview(self.hwnd);
                }
            } else {
                if self.retries > 0 && dialog::is_candidate(fg) {
                    self.retries -= 1;
                    unsafe {
                        SetTimer(
                            self.hwnd,
                            TRACK,
                            if self.retries > 15 { 24 } else { 100 },
                            None,
                        );
                    }
                } else {
                    unsafe {
                        KillTimer(self.hwnd, TRACK);
                    }
                }
                return;
            }
        }
        let Some(target) = self.target else { return };
        let compact = self.folded.contains(&target);
        if !compact
            && self.last_scan.elapsed() >= Duration::from_secs(8)
            && self.down.is_none()
            && self.view.hover.is_none()
        {
            self.scan();
        }
        let Some(place) = target.placement(compact) else {
            self.hide();
            return;
        };
        if self.place != Some(place) || unsafe { IsWindowVisible(self.hwnd) == 0 } {
            if let Surface::Panel(rows) = place.surface {
                self.view.offset = self.view.offset.min(self.view.count().saturating_sub(rows));
            }
            if self.place.is_none() {
                // Only the floating panel casts a shadow. The button sits flush
                // beside the native controls. This class belongs to our single popup.
                unsafe {
                    SetClassLongW(
                        self.hwnd,
                        GCL_STYLE,
                        if compact { 0 } else { CS_DROPSHADOW as i32 },
                    );
                }
            }
            self.place = Some(place);
            unsafe {
                SetWindowPos(
                    self.hwnd,
                    HWND_TOPMOST,
                    place.x,
                    place.y,
                    place.w,
                    place.h,
                    SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_NOOWNERZORDER,
                );
            }
            invalidate(self.hwnd);
        }
    }

    fn received(&mut self) {
        while let Ok(response) = self.receiver.try_recv() {
            match response {
                Response::Recent(id, entries) => {
                    if id == self.history_scan && self.history.enabled {
                        self.popup.set_files(entries, &self.history);
                    }
                }
                Response::Files(id, entries) => {
                    self.view.scanning = false;
                    if !self.panel_active() {
                        continue;
                    }
                    if id != self.generation {
                        // A slow scan outlived a focus change. Do not show stale rows;
                        // refresh the current panel while keeping only one scan in flight.
                        self.scan();
                        continue;
                    }
                    if self.view.files != entries {
                        self.view.files = entries;
                        self.view.offset = 0;
                        self.view.hover = None;
                        self.load_icons();
                    }
                }
                // Icon results are keyed by type, never by a previous dialog's row.
                Response::Icons(icons) => {
                    self.view.icons.complete(icons);
                    if self.panel_active() {
                        self.load_icons();
                    }
                }
                Response::Saved(id, result) if id == self.generation => {
                    self.view.busy = false;
                    match result {
                        Ok(path) => self.pick(path),
                        Err(_) => self.view.message = Some("图片写入失败，请检查临时目录"),
                    }
                }
                // The original dialog closed while this PNG was encoding. It was never handed off.
                Response::Saved(_, Ok(path)) => {
                    let _ = std::fs::remove_file(path);
                }
                Response::Saved(_, Err(_)) => {}
            }
        }
        invalidate(self.hwnd);
    }

    fn pick(&mut self, path: PathBuf) {
        if let Some(t) = self.target {
            self.view.message = Some(match t.pick(&path, self.view.confirm) {
                Ok(()) if self.view.confirm => "已填入路径，在原窗口确认",
                Ok(()) => "已选取文件",
                Err(msg) => msg,
            });
        }
    }
    fn scroll(&mut self, delta: isize) {
        if let Some(Place {
            surface: Surface::Panel(rows),
            ..
        }) = self.place
        {
            self.view.offset = self
                .view
                .offset
                .saturating_add_signed(delta)
                .min(self.view.count().saturating_sub(rows));
            self.view.hover = None;
            invalidate(self.hwnd);
        }
    }
    fn click(&mut self, hit: Hit) {
        self.view.message = None;
        match hit {
            Hit::Close => self.fold(true),
            Hit::Reopen => self.fold(false),
            Hit::Past(id) => {
                if let Some(crate::history::Payload::Image {
                    width,
                    height,
                    bgra,
                }) = self.history.history.get(id).map(|e| &e.value)
                {
                    let (width, height, bgra) = (*width, *height, bgra.clone());
                    self.view.busy = true;
                    let tx = self.sender.clone();
                    let id = self.generation;
                    std::thread::spawn(move || {
                        let pixels = clip::Pixels {
                            width,
                            height,
                            bytes: bgra.to_vec(),
                        };
                        let _ = tx.send(Response::Saved(id, pixels.save()));
                        wake(DONE);
                    });
                }
            }
            Hit::Image => {
                if let Some(image) = &self.view.image {
                    match clip::capture(self.hwnd, image.id) {
                        Ok(pixels) => {
                            self.view.busy = true;
                            let tx = self.sender.clone();
                            let id = self.generation;
                            std::thread::spawn(move || {
                                let _ = tx.send(Response::Saved(id, pixels.save()));
                                wake(DONE);
                            });
                        }
                        Err(message) => self.view.message = Some(message),
                    }
                }
            }
            Hit::Refresh => {
                self.view.image = clip::preview(self.hwnd);
                self.scan();
            }
            Hit::File(k) => {
                if let Some(e) = self.view.files.get(k) {
                    self.pick(e.path.clone());
                }
            }
            Hit::Prev => self.scroll(-1),
            Hit::Next => self.scroll(1),
            Hit::None => {}
        }
        invalidate(self.hwnd);
    }
    fn pointer(&mut self, msg: u32, l: LPARAM) {
        let Some(p) = self.place else { return };
        let hit = self.view.hit(l as i16 as i32, (l >> 16) as i16 as i32, p);
        if msg == WM_MOUSEMOVE {
            unsafe {
                let mut t = TRACKMOUSEEVENT {
                    cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                    dwFlags: TME_LEAVE,
                    hwndTrack: self.hwnd,
                    dwHoverTime: 0,
                };
                TrackMouseEvent(&mut t);
                SetCursor(LoadCursorW(
                    null_mut(),
                    if hit == Hit::None {
                        IDC_ARROW
                    } else {
                        IDC_HAND
                    },
                ));
            }
            if self.view.hover != Some(hit) {
                self.view.hover = Some(hit);
                self.view.message = None;
                invalidate(self.hwnd);
            }
        } else {
            let file = if let Hit::File(i) = hit {
                self.view.files.get(i).map(|e| e.path.clone())
            } else {
                None
            };
            let image = if hit == Hit::Image {
                self.view.image.as_ref().map(|i| i.id)
            } else {
                None
            };
            let edge = (hit, file, image);
            if msg == WM_LBUTTONDOWN {
                self.down = Some(edge)
            } else if self.down.take() == Some(edge) {
                self.click(hit);
            }
        }
    }
    fn draw(&mut self) {
        let Some(p) = self.place else { return };
        if self
            .canvas
            .as_ref()
            .is_none_or(|c| c.dimensions != (p.w, p.h, p.dpi))
        {
            self.canvas = Canvas::new(self.hwnd, p).ok();
        }
        if let Some(c) = &mut self.canvas {
            if c.paint(&self.view, p).is_err() {
                self.canvas = None;
                invalidate(self.hwnd);
            }
        } else {
            self.hide();
        }
    }
    // Explorer may not own a notification area yet when the user signs in.
    fn register_tray(&mut self) {
        unsafe {
            if tray::icon(self.hwnd, NIM_ADD, self.paused)
                || tray::icon(self.hwnd, NIM_MODIFY, self.paused)
            {
                KillTimer(self.hwnd, TRAY_RETRY);
                self.tray_attempts = 0;
            } else if self.tray_attempts < 30 && SetTimer(self.hwnd, TRAY_RETRY, 1000, None) != 0 {
                self.tray_attempts += 1;
            } else {
                KillTimer(self.hwnd, TRAY_RETRY);
                alert("无法创建托盘图标，请在 Windows 资源管理器就绪后重新打开 JustNow。");
                PostMessageW(self.hwnd, WM_CLOSE, 0, 0);
            }
        }
    }
    fn handle(&mut self, msg: u32, w: WPARAM, l: LPARAM) -> Option<isize> {
        match msg {
            CHECK => self.check(true),
            WM_TIMER if w == TRACK => self.check(false),
            WM_TIMER if w == DEMO_START => {
                self.demo_retries = self.demo_retries.saturating_sub(1);
                let fg = unsafe { GetForegroundWindow() };
                demo::attach(fg);
                if demo::is_chooser(fg) {
                    self.check(true);
                }
                if self.demo_retries == 0 || !demo::waiting() {
                    unsafe {
                        KillTimer(self.hwnd, DEMO_START);
                    }
                }
            }
            WM_TIMER if w == TRAY_RETRY => self.register_tray(),
            WM_HOTKEY if w == history_win::HOTKEY as usize => {
                self.history_action(tray::HISTORY, history_window::Origin::current())
            }
            WM_CLIPBOARDUPDATE => {
                if self.history.record(self.hwnd) {
                    self.sync_recording();
                    if self.popup.visible() {
                        self.popup.refresh(&self.history);
                    }
                }
                if !self.panel_active() {
                    return Some(0);
                }
                self.view.image = clip::preview(self.hwnd);
                self.view.message = None;
                invalidate(self.hwnd);
            }
            DONE => self.received(),
            DEMO => self.start_demo(),
            TRAY => {
                // The tray menu temporarily activates our window.
                let origin = if l as u32 == WM_RBUTTONUP && self.history.enabled {
                    history_window::Origin::current()
                } else {
                    None
                };
                let action = match l as u32 {
                    WM_LBUTTONDBLCLK => tray::DEMO,
                    WM_RBUTTONUP => {
                        tray::menu(self.hwnd, self.paused, self.view.confirm, &self.history)
                    }
                    _ => 0,
                };
                match action {
                    tray::EXIT => unsafe {
                        PostMessageW(self.hwnd, WM_CLOSE, 0, 0);
                    },
                    tray::DEMO => self.start_demo(),
                    n if n >= tray::ENABLE => self.history_action(n, origin),
                    tray::PAUSE => {
                        self.paused = !self.paused;
                        tray::icon(self.hwnd, NIM_MODIFY, self.paused);
                        self.check(true);
                    }
                    tray::CONFIRM => {
                        self.view.confirm = !self.view.confirm;
                        invalidate(self.hwnd);
                    }
                    _ => {}
                }
            }
            WM_MOUSEMOVE | WM_LBUTTONDOWN | WM_LBUTTONUP => self.pointer(msg, l),
            WM_MOUSEWHEEL => self.scroll(if (w >> 16) == 0 {
                0
            } else if (w >> 16) as i16 > 0 {
                -1
            } else {
                1
            }),
            WM_MOUSELEAVE => {
                self.down = None;
                self.view.hover = None;
                invalidate(self.hwnd);
            }
            WM_PAINT => unsafe {
                let mut ps = PAINTSTRUCT::default();
                BeginPaint(self.hwnd, &mut ps);
                self.draw();
                EndPaint(self.hwnd, &ps);
            },
            _ if msg == self.taskbar && msg != 0 => {
                self.register_tray();
            }
            _ => return None,
        }
        Some(0)
    }
}

// Messages can nest during native dialog interactions. Do not borrow the UI state twice.
unsafe extern "system" fn proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    match msg {
        WM_MOUSEACTIVATE => return MA_NOACTIVATE as isize,
        WM_ERASEBKGND => return 1,
        WM_DESTROY => {
            tray::icon(hwnd, NIM_DELETE, false);
            unsafe {
                PostQuitMessage(0);
            }
            return 0;
        }
        _ => {}
    }
    let result = APP.with(|app| {
        let mut borrow = app.try_borrow_mut().ok()?;
        borrow.as_mut()?.handle(msg, w, l)
    });
    result.unwrap_or_else(|| unsafe { DefWindowProcW(hwnd, msg, w, l) })
}

pub(crate) fn history_message(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> bool {
    APP.with(|slot| {
        let Ok(mut borrow) = slot.try_borrow_mut() else {
            return false;
        };
        let Some(app) = borrow.as_mut() else {
            return false;
        };
        if app.popup.hwnd != hwnd || !app.history.enabled {
            return false;
        }
        if msg == WM_DRAWITEM && l != 0 {
            // WM_DRAWITEM provides the structure for the duration of this call.
            app.popup.draw(&app.history, unsafe {
                &*(l as *const windows_sys::Win32::UI::Controls::DRAWITEMSTRUCT)
            });
        } else if msg == WM_COMMAND && app.popup.command(&mut app.history, w) {
            app.sync_recording();
        }
        true
    })
}

pub(crate) fn alert(message: &str) {
    unsafe {
        MessageBoxW(
            null_mut(),
            wide(message).as_ptr(),
            wide("JustNow").as_ptr(),
            MB_ICONERROR,
        );
    }
}

pub fn run() {
    let mut args = std::env::args_os().skip(1);
    let mut source = None;
    let mut demo = false;
    let mut autostart = false;
    let mut confirm = false;
    while let Some(arg) = args.next() {
        if arg == "--folder" {
            source = args
                .next()
                .and_then(|v| std::path::absolute(v).ok())
                .filter(|p| p.is_dir());
            if source.is_none() {
                alert("请为 --folder 指定一个有效目录。");
                return;
            }
        } else if arg == "--autostart" {
            autostart = true;
        } else if arg == "--demo" {
            demo = true
        } else if arg == "--confirm" {
            confirm = true
        } else {
            alert("用法：JustNow.exe [--demo] [--confirm] [--folder 目录]");
            return;
        }
    }
    unsafe {
        let class = wide("JustNow.Sidecar.v1");
        let existing = FindWindowW(class.as_ptr(), null());
        if !existing.is_null() {
            if !autostart {
                // Explorer activated the second process. Let the running copy
                // show the chooser in front, but only for this exact executable.
                if let Some((pid, image)) = window_process(existing)
                    && std::env::current_exe().is_ok_and(|exe| exe == image)
                {
                    AllowSetForegroundWindow(pid);
                }
                PostMessageW(existing, DEMO, 0, 0);
            }
            return;
        }
        SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        CoInitializeEx(null_mut(), COINIT_APARTMENTTHREADED as u32);
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSW {
            lpfnWndProc: Some(proc),
            hInstance: instance,
            lpszClassName: class.as_ptr(),
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            style: CS_DROPSHADOW,
            ..Default::default()
        };
        if RegisterClassW(&wc) == 0 {
            alert("无法注册面板窗口");
            return;
        }
        let hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST,
            class.as_ptr(),
            wide("JustNow").as_ptr(),
            WS_POPUP,
            0,
            0,
            1,
            1,
            null_mut(),
            null_mut(),
            instance,
            null_mut(),
        );
        if hwnd.is_null() {
            alert("无法创建面板");
            return;
        }
        WINDOW.store(hwnd, Ordering::Relaxed);
        APP.with(|app| *app.borrow_mut() = Some(App::new(hwnd, source, confirm)));
        let hooks = [EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_DIALOGSTART]
            .map(|e| SetWinEventHook(e, e, null_mut(), Some(changed), 0, 0, WINEVENT_OUTOFCONTEXT));
        if hooks[0].is_null() {
            alert("无法启动窗口监听。");
            return;
        }
        APP.with(|app| {
            if let Some(app) = app.borrow_mut().as_mut() {
                app.register_tray();
                if app.history.enabled {
                    app.history.reset();
                    app.history.bind(hwnd, app.history.key);
                    app.sync_recording();
                }
            }
        });
        std::thread::spawn(files::cleanup);
        wake(CHECK);
        if demo {
            wake(DEMO);
        }
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            if APP.with(|slot| {
                slot.borrow_mut()
                    .as_mut()
                    .is_some_and(|a| a.popup.process(&msg, &mut a.history, hwnd))
            }) {
                continue;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        WINDOW.store(null_mut(), Ordering::Relaxed);
        for hook in hooks {
            if !hook.is_null() {
                UnhookWinEvent(hook);
            }
        }
        if let Some(mut app) = APP.with(|a| a.borrow_mut().take()) {
            app.history.stop(hwnd);
        }
        CoUninitialize();
    }
}
