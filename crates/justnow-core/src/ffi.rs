//! Stable, small C interface for Swift. See include/JustNowCore.h for ownership.
use crate::{MAX_PIXELS, Recent, age, cleanup, save_rgba};
use std::{
    ffi::{CStr, CString, c_char},
    path::Path,
    ptr::null_mut,
};

fn owned(value: Option<&str>) -> *mut c_char {
    value
        .and_then(|s| CString::new(s).ok())
        .map_or(null_mut(), CString::into_raw)
}

#[unsafe(no_mangle)]
pub extern "C" fn jn_recent_new() -> *mut Recent {
    Box::into_raw(Box::new(Recent::default()))
}

/// # Safety
/// The pointer is null or a live handle returned by jn_recent_new. Consumes it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_recent_free(recent: *mut Recent) {
    if !recent.is_null() {
        unsafe { drop(Box::from_raw(recent)) }
    }
}

/// # Safety
/// The handle is exclusively borrowed. Both strings outlive this call and are NUL terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_recent_add(
    recent: *mut Recent,
    dir: *const c_char,
    label: *const c_char,
) -> i32 {
    if dir.is_null() || label.is_null() {
        return 0;
    }
    let Some(scan) = (unsafe { recent.as_mut() }) else {
        return 0;
    };
    let Ok(path) = (unsafe { CStr::from_ptr(dir) }).to_str() else {
        return 0;
    };
    let Ok(label) = (unsafe { CStr::from_ptr(label) }).to_str() else {
        return 0;
    };
    let path = Path::new(path);
    i32::from(path.is_absolute() && scan.add_folder(path, label).is_ok())
}

/// # Safety
/// The pointer is null or a live, immutably borrowed scan.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_recent_count(recent: *const Recent) -> usize {
    unsafe { recent.as_ref() }.map_or(0, |r| r.entries().len())
}

/// # Safety
/// The pointer is null or a live, immutably borrowed scan.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_recent_path(recent: *const Recent, index: usize) -> *mut c_char {
    owned(
        unsafe { recent.as_ref() }
            .and_then(|r| r.entries().get(index))
            .and_then(|entry| entry.path.to_str()),
    )
}

/// # Safety
/// The pointer is null or a live, immutably borrowed scan.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_recent_label(recent: *const Recent, index: usize) -> *mut c_char {
    owned(
        unsafe { recent.as_ref() }
            .and_then(|r| r.entries().get(index))
            .map(|entry| entry.origin.as_str()),
    )
}

/// # Safety
/// The pointer is null or a live, immutably borrowed scan.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_recent_age(recent: *const Recent, index: usize) -> *mut c_char {
    let value = unsafe { recent.as_ref() }
        .and_then(|r| r.entries().get(index))
        .map(|entry| age(entry.modified.elapsed().unwrap_or_default()));
    owned(value.as_deref())
}

/// # Safety
/// A null pointer or an unchanged string allocated by this library, passed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_string_free(value: *mut c_char) {
    if !value.is_null() {
        unsafe { drop(CString::from_raw(value)) }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn jn_max_pixels() -> u64 {
    MAX_PIXELS
}

fn straighten_alpha(buf: &mut [u8]) {
    for pixel in buf.as_chunks_mut::<4>().0 {
        let alpha = u32::from(pixel[3]);
        if alpha == 255 {
            continue;
        }
        for v in &mut pixel[..3] {
            *v = (u32::from(*v) * 255 + alpha / 2)
                .checked_div(alpha)
                .unwrap_or(0)
                .min(255) as u8;
        }
    }
}

/// # Safety
/// The pointer must be readable for length bytes throughout this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jn_save_premultiplied_rgba(
    w: u32,
    h: u32,
    bytes: *const u8,
    length: usize,
) -> *mut c_char {
    let pixels = u64::from(w) * u64::from(h);
    if bytes.is_null() || pixels == 0 || pixels > MAX_PIXELS || length as u64 != pixels * 4 {
        return null_mut();
    }
    let mut data = unsafe { std::slice::from_raw_parts(bytes, length) }.to_vec();
    straighten_alpha(&mut data);
    let Ok(path) = save_rgba(w, h, &data) else {
        return null_mut();
    };
    owned(path.to_str())
}

#[unsafe(no_mangle)]
pub extern "C" fn jn_cleanup() {
    cleanup()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn corrects_alpha() {
        let mut data = [64, 32, 0, 128, 153, 99, 7, 0, 0, 4, 255, 255];
        straighten_alpha(&mut data);
        assert_eq!(data, [128, 64, 0, 128, 0, 0, 0, 0, 0, 4, 255, 255]);
    }

    #[test]
    fn bad_parameters_do_not_select_a_folder_or_write() {
        unsafe {
            let scan = jn_recent_new();
            assert_eq!(jn_recent_add(scan, c".".as_ptr(), c"bad".as_ptr()), 0);
            assert_eq!(jn_recent_count(scan), 0);
            assert!(jn_recent_path(scan, usize::MAX).is_null());
            jn_recent_free(scan);
            assert!(jn_save_premultiplied_rgba(1, 1, [0; 3].as_ptr(), 3).is_null());
            assert!(jn_save_premultiplied_rgba(u32::MAX, u32::MAX, std::ptr::null(), 0).is_null());
            jn_string_free(null_mut());
        }
    }
}
