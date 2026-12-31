//! One explicit selection permits one paste. Only retry observing the UI, never sending input.
use std::time::Duration;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Focus {
    Restoring,
    Match,
    Changed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    Wait,
    CopyOnly,
    Paste,
}

fn decide(elapsed: Duration, focus: Focus, clipboard_matches: bool, keys_down: bool) -> Action {
    if elapsed >= Duration::from_millis(550) || !clipboard_matches || focus == Focus::Changed {
        Action::CopyOnly
    } else if elapsed < Duration::from_millis(32) || focus == Focus::Restoring || keys_down {
        Action::Wait
    } else {
        Action::Paste
    }
}

#[cfg(windows)]
pub(crate) use native::{Origin, Pending};

#[cfg(windows)]
mod native {
    use super::{Action, Focus, decide};
    use std::time::Instant;
    use windows_sys::Win32::{
        Foundation::HWND,
        System::DataExchange::{GetClipboardOwner, GetClipboardSequenceNumber},
        UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
    };

    #[derive(Clone, Copy)]
    pub(crate) struct Origin {
        window: HWND,
        field: HWND,
        pid: u32,
        thread: u32,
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
                    || gui.hwndActive != window
                    || gui.hwndFocus.is_null()
                    || GetForegroundWindow() != window
                {
                    return None;
                }
                Some(Self {
                    window,
                    field: gui.hwndFocus,
                    pid,
                    thread,
                })
            }
        }

        fn alive(self) -> bool {
            unsafe {
                let mut pid = 0;
                GetWindowThreadProcessId(self.window, &mut pid) == self.thread
                    && pid == self.pid
                    && IsWindow(self.field) != 0
                    && IsWindowVisible(self.window) != 0
                    && IsIconic(self.window) == 0
                    && IsWindowEnabled(self.window) != 0
            }
        }

        // Only hand back the foreground while the user is still in our popup.
        // SW_HIDE alone can activate a different window in the Z order.
        pub(crate) fn hand_back(self, popup: HWND) -> bool {
            unsafe {
                if !self.alive() || GetForegroundWindow() != popup {
                    return false;
                }
                SetForegroundWindow(self.window);
                true
            }
        }

        fn focus(self, popup: HWND) -> Focus {
            unsafe {
                if !self.alive() {
                    return Focus::Changed;
                }
                let front = GetForegroundWindow();
                if front.is_null() || front == popup {
                    return Focus::Restoring;
                }
                if front != self.window {
                    return Focus::Changed;
                }
                let mut gui = GUITHREADINFO {
                    cbSize: size_of::<GUITHREADINFO>() as u32,
                    ..Default::default()
                };
                if GetGUIThreadInfo(self.thread, &mut gui) == 0
                    || gui.hwndActive.is_null()
                    || gui.hwndFocus.is_null()
                {
                    return Focus::Restoring;
                }
                if gui.hwndActive != self.window
                    || gui.hwndFocus != self.field
                    || gui.flags
                        & (GUI_INMENUMODE | GUI_INMOVESIZE | GUI_POPUPMENUMODE | GUI_SYSTEMMENUMODE)
                        != 0
                    || GetForegroundWindow() != self.window
                {
                    return Focus::Changed;
                }
                Focus::Match
            }
        }
    }

    pub(crate) struct Pending {
        origin: Origin,
        version: u32,
        start: Instant,
    }

    impl Pending {
        pub(crate) fn new(origin: Origin, version: u32) -> Self {
            Self {
                origin,
                version,
                start: Instant::now(),
            }
        }
        // None means the target is still restoring. A result consumes the
        // request even if Windows only accepted part of the key sequence.
        pub(crate) fn poll(&self, popup: HWND, owner: HWND) -> Option<bool> {
            unsafe {
                let focus = self.origin.focus(popup);
                let modifiers = [
                    VK_CONTROL, VK_MENU, VK_SHIFT, VK_LWIN, VK_RWIN, VK_V, VK_RETURN,
                ]
                .iter()
                .any(|key| GetAsyncKeyState(*key as i32) < 0);
                let unchanged = self.version != 0
                    && GetClipboardOwner() == owner
                    && GetClipboardSequenceNumber() == self.version;
                match decide(self.start.elapsed(), focus, unchanged, modifiers) {
                    Action::Wait => None,
                    Action::CopyOnly => Some(false),
                    Action::Paste => {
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
                        Some(
                            self.origin.focus(popup) == Focus::Match
                                && GetClipboardSequenceNumber() == self.version
                                && SendInput(
                                    events.len() as u32,
                                    events.as_ptr(),
                                    size_of::<INPUT>() as i32,
                                ) == events.len() as u32,
                        )
                    }
                }
            }
        }
        pub(crate) fn version(&self) -> u32 {
            self.version
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn slow_focus_and_held_shortcut_can_recover() {
        let at = Duration::from_millis;
        assert_eq!(decide(at(16), Focus::Match, true, false), Action::Wait);
        assert_eq!(decide(at(25), Focus::Restoring, true, false), Action::Wait);
        assert_eq!(decide(at(60), Focus::Match, true, true), Action::Wait);
        assert_eq!(decide(at(110), Focus::Match, true, false), Action::Paste);
    }
    #[test]
    fn new_target_clipboard_or_deadline_cancel_immediately() {
        let at = Duration::from_millis;
        assert_eq!(
            decide(at(10), Focus::Changed, true, false),
            Action::CopyOnly
        );
        assert_eq!(
            decide(at(10), Focus::Restoring, false, true),
            Action::CopyOnly
        );
        assert_eq!(decide(at(50), Focus::Match, false, false), Action::CopyOnly);
        assert_eq!(decide(at(550), Focus::Match, true, false), Action::CopyOnly);
    }
}
