//! Platform-independent ranking and image storage. The caller must supply
//! all source directories. There is deliberately no implicit home-folder scan.
#[cfg(feature = "ffi")]
mod ffi;
mod files;
mod images;

pub use files::{Entry, Recent, age};
pub use images::{MAX_PIXELS, cleanup, save_rgba};
