#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]
#[cfg(windows)]
mod app;
#[cfg(windows)]
mod clip;
#[cfg(any(windows, test))]
mod demo;
#[cfg(windows)]
mod dialog;
#[cfg(any(windows, test))]
mod file_icons;
#[cfg(windows)]
mod files;
#[cfg(any(windows, test))]
mod history;
#[cfg(any(windows, test))]
mod history_image;
#[cfg(any(windows, test))]
mod history_paste;
#[cfg(any(windows, test))]
mod history_row;
#[cfg(windows)]
mod history_win;
#[cfg(windows)]
mod history_window;
#[cfg(windows)]
mod panel;
#[cfg(windows)]
mod startup;
#[cfg(windows)]
mod tray;

#[cfg(windows)]
use app::{TRAY, alert, wide};

#[cfg(windows)]
fn main() {
    app::run()
}

#[cfg(not(windows))]
fn main() {
    eprintln!("The native Mac app is built with macos/build.sh. See macos/README.md.");
    std::process::exit(1);
}
