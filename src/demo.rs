//! The trial uses the system's modern Open dialog. Size only our own chooser,
//! once, leaving the same gap as the regular panel on the right.
fn initial_frame(work_w: i32, work_h: i32, dpi: u32, panel_width: i32) -> (i32, i32, i32, i32) {
    let px = |n: i32| (n * dpi as i32 + 48) / 96;
    let margin = px(12);
    let room = (work_w - 2 * margin).max(1);
    let side = px(panel_width) + px(6);
    let reserved = if room - side >= px(560) { side } else { 0 };
    let w = px(940).min(room - reserved);
    let h = px(640).min((work_h - 2 * margin).max(1));
    ((work_w - w - reserved) / 2, (work_h - h) / 2, w, h)
}

#[cfg(windows)]
pub(crate) use native::{attach, is_chooser, show, waiting};

#[cfg(windows)]
mod native {
    use crate::{app, dialog, wide};
    use std::{
        ffi::c_void,
        ptr::null_mut,
        sync::atomic::{AtomicBool, AtomicPtr, Ordering},
    };
    use windows::{
        Win32::{
            Foundation::ERROR_CANCELLED,
            System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, CoTaskMemFree},
            UI::Shell::{
                FOS_DONTADDTORECENT, FOS_FILEMUSTEXIST, FOS_FORCEFILESYSTEM, FOS_NOCHANGEDIR,
                FileOpenDialog, IFileOpenDialog, SIGDN_FILESYSPATH,
            },
        },
        core::{GUID, PCWSTR, Result},
    };
    use windows_sys::Win32::{
        Foundation::HWND,
        Graphics::Gdi::*,
        System::Com::*,
        UI::{
            HiDpi::GetDpiForWindow, Input::KeyboardAndMouse::IsWindowEnabled,
            WindowsAndMessaging::*,
        },
    };

    const TITLE: &str = "JustNow · 体验选取（仅本地测试）";
    static ACTIVE: AtomicBool = AtomicBool::new(false);
    static WINDOW: AtomicPtr<c_void> = AtomicPtr::new(null_mut());

    pub fn waiting() -> bool {
        ACTIVE.load(Ordering::Acquire) && WINDOW.load(Ordering::Acquire).is_null()
    }

    fn our_process(hwnd: HWND) -> bool {
        let mut pid = 0;
        unsafe {
            GetWindowThreadProcessId(hwnd, &mut pid);
        }
        pid == std::process::id()
    }

    pub fn is_chooser(hwnd: HWND) -> bool {
        !hwnd.is_null() && WINDOW.load(Ordering::Acquire) == hwnd && our_process(hwnd)
    }

    // Invoked on the app thread by both foreground events and the short-lived
    // startup timer. The first event may precede the window, caption or OK button.
    pub fn attach(hwnd: HWND) {
        if !waiting() || hwnd.is_null() || !our_process(hwnd) || !dialog::is_candidate(hwnd) {
            return;
        }
        unsafe {
            if IsWindowVisible(hwnd) == 0
                || IsWindowEnabled(hwnd) == 0
                || IsIconic(hwnd) != 0
                || GetDlgItem(hwnd, IDOK).is_null()
                || dialog::text(hwnd).as_deref() != Some(TITLE)
                || !our_process(hwnd)
            {
                return;
            }
            WINDOW.store(hwnd, Ordering::Release);
            let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            if GetMonitorInfoW(monitor, &mut info) != 0 {
                let area = info.rcWork;
                let (x, y, w, h) = super::initial_frame(
                    area.right - area.left,
                    area.bottom - area.top,
                    GetDpiForWindow(hwnd).max(96),
                    dialog::WIDTH,
                );
                SetWindowPos(
                    hwnd,
                    null_mut(),
                    area.left + x,
                    area.top + y,
                    w,
                    h,
                    SWP_NOACTIVATE | SWP_NOZORDER | SWP_ASYNCWINDOWPOS,
                );
            }
        }
    }

    fn choose() -> Result<Option<String>> {
        unsafe {
            let chooser: IFileOpenDialog =
                CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
            // Keep trial state separate from the application-exclusion chooser.
            chooser.SetClientGuid(&GUID::from_u128(0x496a85d2_c48b_40cd_bfe6_85de151975f3))?;
            chooser.SetOptions(
                chooser.GetOptions()?
                    | FOS_DONTADDTORECENT
                    | FOS_FILEMUSTEXIST
                    | FOS_FORCEFILESYSTEM
                    | FOS_NOCHANGEDIR,
            )?;
            chooser.SetTitle(PCWSTR(wide(TITLE).as_ptr()))?;
            let result = chooser.Show(None);
            if let Err(e) = result {
                return if e.code() == ERROR_CANCELLED.to_hresult() {
                    Ok(None)
                } else {
                    Err(e)
                };
            }
            let path = chooser.GetResult()?.GetDisplayName(SIGDN_FILESYSPATH)?;
            let value = String::from_utf16_lossy(path.as_wide());
            CoTaskMemFree(Some(path.0.cast()));
            Ok(Some(value))
        }
    }

    pub fn show() {
        if ACTIVE.swap(true, Ordering::AcqRel) {
            let hwnd = WINDOW.load(Ordering::Acquire);
            if is_chooser(hwnd) {
                unsafe {
                    if IsIconic(hwnd) != 0 {
                        ShowWindowAsync(hwnd, SW_RESTORE);
                    }
                    SetForegroundWindow(hwnd);
                }
                app::dialog_changed();
            }
            return;
        }
        std::thread::spawn(|| unsafe {
            let init = CoInitializeEx(null_mut(), COINIT_APARTMENTTHREADED as u32);
            let result = if init >= 0 {
                let result = choose();
                CoUninitialize();
                result
            } else {
                Err(windows::core::Error::from_hresult(windows::core::HRESULT(
                    init,
                )))
            };
            WINDOW.store(null_mut(), Ordering::Release);
            ACTIVE.store(false, Ordering::Release);
            app::dialog_changed();
            match result {
                Ok(Some(path)) => {
                    let msg = wide(&format!("已选中以下文件，仅显示路径，不会上传。\n\n{path}"));
                    MessageBoxW(
                        null_mut(),
                        msg.as_ptr(),
                        wide("JustNow").as_ptr(),
                        MB_OK | MB_ICONINFORMATION,
                    );
                }
                Ok(None) => {}
                Err(_) => app::alert("无法打开体验选取窗口，请重试。"),
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::initial_frame;

    #[test]
    fn first_show_reserves_the_right_panel_at_common_scales() {
        for (width, height, dpi) in [
            (1366, 728, 96),
            (1920, 1040, 120),
            (1920, 1040, 144),
            (2560, 1380, 192),
        ] {
            let (x, y, w, h) = initial_frame(width, height, dpi, 336);
            let px = |v: i32| (v * dpi as i32 + 48) / 96;
            assert!(w >= px(900) && h >= px(640));
            assert!(x >= px(6) && x + w + px(6) + px(336) + px(6) <= width);
            assert!(y >= 0 && y + h <= height);
        }
    }

    #[test]
    fn compact_work_area_keeps_a_usable_chooser() {
        let (x, y, w, h) = initial_frame(1024, 700, 96, 336);
        assert!(w >= 600 && x + w + 342 <= 1024 && y + h <= 700);
        let (x, y, w, h) = initial_frame(800, 550, 96, 336);
        assert!(w >= 560 && x + w <= 800 && y + h <= 550);
    }
}
