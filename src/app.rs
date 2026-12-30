use crate::{clip, dialog, files, panel, tray};
use dialog::{Dialog, Place, Surface};
use panel::{Canvas, Content, Hit};
use std::{
    cell::RefCell,
    ffi::c_void,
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
    System::{Com::*, DataExchange::*, LibraryLoader::*},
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
static WINDOW: AtomicPtr<c_void> = AtomicPtr::new(null_mut());
thread_local! {
    static APP:RefCell<Option<App>>=const{RefCell::new(None)};
}

pub fn wide(v: &str) -> Vec<u16> {
    v.encode_utf16().chain([0]).collect()
}

enum Response {
    Files(u64, Vec<files::Entry>),
    Saved(u64, std::io::Result<PathBuf>),
}
struct App {
    hwnd: HWND,
    target: Option<Dialog>,
    seen: HWND,
    folded: Vec<Dialog>,
    retries: u8,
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
}

fn wake(msg: u32) {
    let hwnd = WINDOW.load(Ordering::Relaxed);
    if !hwnd.is_null() {
        unsafe {
            PostMessageW(hwnd, msg, 0, 0);
        }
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
    wake(CHECK);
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
        unsafe {
            RemoveClipboardFormatListener(self.hwnd);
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

    fn check(&mut self, changed: bool) {
        let fg = unsafe { GetForegroundWindow() };

        if fg != self.seen {
            self.seen = fg;
            // A different foreground window should hide, not forget, a folded dialog.
            self.folded.retain(|t| t.alive());
            self.hide();
        }
        if self.paused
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
                    unsafe {
                        AddClipboardFormatListener(self.hwnd);
                    }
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
        if self.place != Some(place) {
            if let Surface::Panel(rows) = place.surface {
                self.view.offset = self
                    .view
                    .offset
                    .min(self.view.files.len().saturating_sub(rows));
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
                .min(self.view.files.len().saturating_sub(rows));
            self.view.hover = None;
            invalidate(self.hwnd);
        }
    }
    fn click(&mut self, hit: Hit) {
        self.view.message = None;
        match hit {
            Hit::Close => self.fold(true),
            Hit::Reopen => self.fold(false),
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
        if let Some(c) = &self.canvas {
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
            WM_TIMER if w == TRAY_RETRY => self.register_tray(),
            WM_CLIPBOARDUPDATE if self.panel_active() => {
                self.view.image = clip::preview(self.hwnd);
                self.view.message = None;
                invalidate(self.hwnd);
            }
            DONE => self.received(),
            DEMO => dialog::demo(),
            TRAY => {
                let action = match l as u32 {
                    WM_LBUTTONDBLCLK => tray::DEMO,
                    WM_RBUTTONUP => tray::menu(self.hwnd, self.paused, self.view.confirm),
                    _ => 0,
                };
                match action {
                    tray::EXIT => unsafe {
                        PostMessageW(self.hwnd, WM_CLOSE, 0, 0);
                    },
                    tray::DEMO => dialog::demo(),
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
            }
        });
        std::thread::spawn(files::cleanup);
        wake(CHECK);
        if demo {
            wake(DEMO);
        }
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        WINDOW.store(null_mut(), Ordering::Relaxed);
        for hook in hooks {
            if !hook.is_null() {
                UnhookWinEvent(hook);
            }
        }
        APP.with(|a| a.borrow_mut().take());
        CoUninitialize();
    }
}
