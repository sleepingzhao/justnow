use crate::{TRAY, alert, startup::Startup, wide};
use std::ptr::null_mut;
use windows_sys::Win32::{
    Foundation::*,
    System::LibraryLoader::GetModuleHandleW,
    UI::{Shell::*, WindowsAndMessaging::*},
};

pub const DEMO: u32 = 1;
pub const PAUSE: u32 = 2;
pub const CONFIRM: u32 = 3;
pub const EXIT: u32 = 4;
const AUTOSTART: u32 = 5;
pub const ENABLE: u32 = 6;
pub const HISTORY: u32 = 7;
pub const STOP_RECORD: u32 = 8;
pub const CLEAR: u32 = 9;
pub const EXCLUDE: u32 = 11;
pub const SHORTCUT: u32 = 100;
pub const ALLOW: u32 = 200;

pub fn icon(hwnd: HWND, command: u32, paused: bool) -> bool {
    unsafe {
        let mut data = NOTIFYICONDATAW {
            cbSize: size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: hwnd,
            uID: 1,
            uFlags: NIF_ICON | NIF_TIP | NIF_MESSAGE,
            uCallbackMessage: TRAY,
            hIcon: LoadIconW(GetModuleHandleW(null_mut()), 1usize as _),
            ..Default::default()
        };
        let tip = wide(if paused {
            "JustNow · 文件框跟随已暂停"
        } else {
            "JustNow · 双击体验文件选取，右键打开菜单"
        });
        data.szTip[..tip.len()].copy_from_slice(&tip);
        Shell_NotifyIconW(command, &data) != 0
    }
}
pub fn menu(
    hwnd: HWND,
    paused: bool,
    confirm: bool,
    history: &crate::history_win::Recorder,
) -> u32 {
    unsafe {
        let h = CreatePopupMenu();
        if h.is_null() {
            return 0;
        }
        let add = |id: u32, checked: bool, title: &str| {
            AppendMenuW(
                h,
                if checked { MF_CHECKED } else { MF_STRING },
                id as usize,
                wide(title).as_ptr(),
            );
        };
        add(DEMO, false, "体验文件选取…");
        AppendMenuW(h, MF_SEPARATOR, 0, null_mut());
        add(ENABLE, history.enabled, "启用剪贴板历史");
        if history.enabled {
            let msg = if history.registered {
                format!("剪贴板历史\tCtrl+Alt+{}", history.key)
            } else {
                "剪贴板历史（快捷键冲突）".into()
            };
            add(HISTORY, false, &msg);
            add(STOP_RECORD, history.paused, "暂停记录剪贴板");
            let keys = CreatePopupMenu();
            for (i, key) in ('A'..='Z').enumerate() {
                AppendMenuW(
                    keys,
                    if key == history.key {
                        MF_CHECKED
                    } else {
                        MF_STRING
                    },
                    SHORTCUT as usize + i,
                    wide(&format!("Ctrl + Alt + {key}")).as_ptr(),
                );
            }
            AppendMenuW(h, MF_POPUP, keys as usize, wide("修改快捷键").as_ptr());
            let apps = CreatePopupMenu();
            AppendMenuW(
                apps,
                MF_STRING,
                EXCLUDE as usize,
                wide("添加排除应用…").as_ptr(),
            );
            for (i, name) in history.excluded.iter().enumerate() {
                AppendMenuW(
                    apps,
                    MF_STRING,
                    ALLOW as usize + i,
                    wide(&format!("移除 {}", name.replace('&', "&&"))).as_ptr(),
                );
            }
            AppendMenuW(h, MF_POPUP, apps as usize, wide("排除应用").as_ptr());
            add(CLEAR, false, "清空历史和收藏");
        }
        AppendMenuW(h, MF_SEPARATOR, 0, null_mut());
        add(CONFIRM, confirm, "只填入路径，手动确认");
        let startup = Startup::load();
        add(
            AUTOSTART,
            startup.as_ref().is_ok_and(Startup::enabled),
            if startup.is_ok() {
                "开机自启"
            } else {
                "开机自启（无法读取）"
            },
        );
        add(PAUSE, paused, "暂停跟随文件框");
        AppendMenuW(h, MF_SEPARATOR, 0, null_mut());
        add(EXIT, false, "退出 JustNow");
        let mut pos = POINT::default();
        GetCursorPos(&mut pos);
        SetForegroundWindow(hwnd);
        let picked = TrackPopupMenu(
            h,
            TPM_RETURNCMD | TPM_RIGHTBUTTON,
            pos.x,
            pos.y,
            0,
            hwnd,
            null_mut(),
        ) as u32;
        PostMessageW(hwnd, WM_NULL, 0, 0);
        DestroyMenu(h);
        if picked == AUTOSTART
            && let Err(e) = startup.and_then(|s| s.select())
        {
            alert(&format!("未能更新开机自启设置。\n\n{e}"));
        }
        picked
    }
}
