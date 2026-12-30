//! Per-user startup. Only a tray menu selection may modify the Run value.
use crate::wide;
use std::{
    ffi::OsString,
    io,
    os::windows::ffi::{OsStrExt, OsStringExt},
    path::Path,
    ptr::null_mut,
};
use windows_sys::{
    Win32::{Foundation::*, System::Registry::*, UI::WindowsAndMessaging::*},
    core::w,
};

const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
const NAME: *const u16 = w!("JustNow");

pub struct Startup {
    key: Vec<u16>,
    command: OsString,
    previous: Option<OsString>,
}

impl Startup {
    pub fn load() -> io::Result<Self> {
        Self::at(RUN, &std::env::current_exe()?)
    }

    fn at(key: &str, exe: &Path) -> io::Result<Self> {
        let key = wide(key);
        let mut command = OsString::from("\"");
        command.push(exe);
        command.push("\" --autostart");
        let previous = read(&key)?;
        Ok(Self {
            key,
            command,
            previous,
        })
    }

    pub fn enabled(&self) -> bool {
        self.previous
            .as_ref()
            .is_some_and(|v| v.eq_ignore_ascii_case(&self.command))
    }

    pub fn select(&self) -> io::Result<()> {
        // Never silently take over another installation's startup entry.
        if self.previous.is_some() && !self.enabled() {
            let answer = unsafe {
                MessageBoxW(
                    null_mut(),
                    w!("启动项中已有其他路径或参数的 JustNow。要改为从当前程序位置启动吗？"),
                    w!("JustNow · 开机自启"),
                    MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION,
                )
            };
            if answer != IDYES {
                return Ok(());
            }
        }
        self.apply()
    }

    fn apply(&self) -> io::Result<()> {
        if read(&self.key)? != self.previous {
            return Err(io::Error::other("启动项已被其他程序修改，请重新打开菜单。"));
        }
        let enable = !self.enabled();
        let result = if enable {
            let text: Vec<u16> = self.command.encode_wide().chain([0]).collect();
            if text.len() > 261 {
                return Err(io::Error::other(
                    "启动命令超过 260 个字符，请将程序移到较短的路径。",
                ));
            }
            unsafe {
                RegSetKeyValueW(
                    HKEY_CURRENT_USER,
                    self.key.as_ptr(),
                    NAME,
                    REG_SZ,
                    text.as_ptr().cast(),
                    size_of_val(text.as_slice()) as u32,
                )
            }
        } else {
            unsafe { RegDeleteKeyValueW(HKEY_CURRENT_USER, self.key.as_ptr(), NAME) }
        };
        if result != ERROR_SUCCESS {
            return Err(io::Error::from_raw_os_error(result as i32));
        }
        if read(&self.key)?.as_ref() != enable.then_some(&self.command) {
            return Err(io::Error::other(
                "无法验证开机自启设置，请检查 Windows 启动应用设置。",
            ));
        }
        Ok(())
    }
}

fn read(key: &[u16]) -> io::Result<Option<OsString>> {
    let mut data = [0u16; 1024];
    let mut bytes = size_of_val(&data) as u32;
    let code = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            key.as_ptr(),
            NAME,
            RRF_RT_REG_SZ,
            null_mut(),
            data.as_mut_ptr().cast(),
            &mut bytes,
        )
    };
    match code {
        ERROR_FILE_NOT_FOUND | ERROR_PATH_NOT_FOUND => Ok(None),
        ERROR_SUCCESS => {
            let value = &data[..bytes as usize / 2];
            Ok(Some(OsString::from_wide(
                value.strip_suffix(&[0]).unwrap_or(value),
            )))
        }
        _ => Err(io::Error::from_raw_os_error(code as i32)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::SystemTime;

    #[test]
    fn per_user_toggle_and_stale_menu() {
        // Test against a disposable, non-startup key. Never modify login behavior in tests.
        let suffix = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let key = format!(r"Software\JustNow-Test-{}-{suffix}", std::process::id());
        let exe = Path::new(r"D:\我的 工具\JustNow.exe");
        let first = Startup::at(&key, exe).unwrap();
        assert!(first.previous.is_none());
        assert!(!first.enabled());
        first.apply().unwrap();
        let active = Startup::at(&key, exe).unwrap();
        assert!(active.enabled());
        assert_eq!(
            active.previous.as_ref().unwrap(),
            r#""D:\我的 工具\JustNow.exe" --autostart"#
        );
        assert!(first.apply().is_err());
        let other = Startup::at(&key, Path::new(r"E:\JustNow.exe")).unwrap();
        assert!(!other.enabled());
        active.apply().unwrap();
        assert_eq!(read(&active.key).unwrap(), None);
        assert_eq!(
            unsafe { RegDeleteKeyW(HKEY_CURRENT_USER, active.key.as_ptr()) },
            ERROR_SUCCESS
        );
    }
}
