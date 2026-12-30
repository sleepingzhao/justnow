use std::{io, path::PathBuf, ptr::null_mut};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    System::{DataExchange::*, Ole::CF_BITMAP},
};

#[derive(Clone)]
pub struct Preview {
    pub id: u32,
    pub size: (u32, u32),
    pub thumbnail: Vec<u8>,
    pub thumb_size: (u32, u32),
}

struct Clipboard;
impl Drop for Clipboard {
    fn drop(&mut self) {
        unsafe {
            CloseClipboard();
        }
    }
}

fn bitmap(window: HWND) -> Option<(Clipboard, HBITMAP, u32, u32)> {
    unsafe {
        if IsClipboardFormatAvailable(CF_BITMAP as u32) == 0 || OpenClipboard(window) == 0 {
            return None;
        }
        let guard = Clipboard;
        let bm = GetClipboardData(CF_BITMAP as u32);
        let mut info = BITMAP::default();
        if bm.is_null()
            || GetObjectW(
                bm,
                size_of::<BITMAP>() as i32,
                (&mut info as *mut BITMAP).cast(),
            ) == 0
            || info.bmWidth <= 0
            || info.bmHeight <= 0
        {
            return None;
        }
        Some((guard, bm, info.bmWidth as u32, info.bmHeight as u32))
    }
}

// Display a bounded thumbnail. Never take ownership of the clipboard bitmap.
pub fn preview(window: HWND) -> Option<Preview> {
    let (_guard, bm, w, h) = bitmap(window)?;
    Some(thumbnail(bm, w, h))
}

pub fn preview_pixels(w: u32, h: u32, bytes: &[u8]) -> Preview {
    let scale = (112.0 / w as f64).min(80.0 / h as f64).min(1.);
    let tw = (w as f64 * scale).round().max(1.) as u32;
    let th = (h as f64 * scale).round().max(1.) as u32;
    let mut thumbnail = Vec::with_capacity((tw * th * 4) as usize);
    for y in 0..th {
        for x in 0..tw {
            let i = (((y * h / th) * w + x * w / tw) * 4) as usize;
            thumbnail.extend_from_slice(&bytes[i..i + 4]);
        }
    }
    Preview {
        id: 0,
        size: (w, h),
        thumbnail,
        thumb_size: (tw, th),
    }
}

fn thumbnail(bm: HBITMAP, w: u32, h: u32) -> Preview {
    let scale = (112.0 / w as f64).min(80.0 / h as f64).min(1.);
    let tw = (w as f64 * scale).round().max(1.) as i32;
    let th = (h as f64 * scale).round().max(1.) as i32;
    let mut data = vec![];
    unsafe {
        let src = CreateCompatibleDC(null_mut());
        let dst = CreateCompatibleDC(null_mut());
        let mut bits = null_mut();
        let tmp = CreateDIBSection(dst, &dib(tw, th), DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        if !src.is_null() && !dst.is_null() && !tmp.is_null() && !bits.is_null() {
            let old = SelectObject(src, bm);
            let old_dst = SelectObject(dst, tmp);
            SetStretchBltMode(dst, HALFTONE);
            SetBrushOrgEx(dst, 0, 0, null_mut());
            if !old.is_null()
                && !old_dst.is_null()
                && StretchBlt(dst, 0, 0, tw, th, src, 0, 0, w as i32, h as i32, SRCCOPY) != 0
            {
                GdiFlush();
                data =
                    std::slice::from_raw_parts(bits.cast::<u8>(), (tw * th * 4) as usize).to_vec();
            }
            SelectObject(dst, old_dst);
            SelectObject(src, old);
        }
        if !tmp.is_null() {
            DeleteObject(tmp);
        }
        if !dst.is_null() {
            DeleteDC(dst);
        }
        if !src.is_null() {
            DeleteDC(src);
        }
        Preview {
            id: GetClipboardSequenceNumber(),
            size: (w, h),
            thumbnail: data,
            thumb_size: (tw as u32, th as u32),
        }
    }
}

pub(crate) fn dib(w: i32, h: i32) -> BITMAPINFO {
    BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: w,
            biHeight: -h,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..Default::default()
        },
        ..Default::default()
    }
}

pub struct Pixels {
    pub width: u32,
    pub height: u32,
    pub bytes: Vec<u8>,
}

pub fn capture(window: HWND, id: u32) -> Result<Pixels, &'static str> {
    let (_guard, bm, w, h) = bitmap(window).ok_or("无法读取剪贴板，请重试")?;
    if unsafe { GetClipboardSequenceNumber() } != id {
        return Err("剪贴板已改变，请重新选择");
    }
    read_pixels(bm, w, h)
}
pub(crate) fn history_bitmap() -> Option<crate::history::Payload> {
    // Caller already owns the clipboard. Reject oversized bitmaps before allocation.
    let mut info = BITMAP::default();
    let bm = unsafe { GetClipboardData(CF_BITMAP as u32) };
    if bm.is_null()
        || unsafe {
            GetObjectW(
                bm,
                size_of::<BITMAP>() as i32,
                (&mut info as *mut BITMAP).cast(),
            )
        } == 0
        || info.bmWidth <= 0
        || info.bmHeight <= 0
        || info.bmWidth as u64 * info.bmHeight as u64 > crate::history::MAX_PIXELS
    {
        return None;
    }
    let mut p = read_pixels(bm, info.bmWidth as u32, info.bmHeight as u32).ok()?;
    for pixel in p.bytes.as_chunks_mut::<4>().0 {
        pixel[3] = 255;
    }
    Some(crate::history::Payload::Image {
        width: p.width,
        height: p.height,
        bgra: p.bytes.into(),
    })
}

fn read_pixels(bm: HBITMAP, w: u32, h: u32) -> Result<Pixels, &'static str> {
    if u64::from(w) * u64::from(h) > justnow_core::MAX_PIXELS {
        return Err("图像超过 4000 万像素，请先另存");
    }
    let mut bytes = vec![0u8; (w * h * 4) as usize];
    unsafe {
        let dc = CreateCompatibleDC(null_mut());
        if dc.is_null() {
            return Err("无法读取图像");
        }
        let rows = GetDIBits(
            dc,
            bm,
            0,
            h,
            bytes.as_mut_ptr().cast(),
            &mut dib(w as i32, h as i32),
            DIB_RGB_COLORS,
        );
        DeleteDC(dc);
        if rows != h as i32 {
            return Err("无法读取图像");
        }
    }
    Ok(Pixels {
        width: w,
        height: h,
        bytes,
    })
}

impl Pixels {
    pub fn save(mut self) -> io::Result<PathBuf> {
        for pixel in self.bytes.as_chunks_mut::<4>().0 {
            pixel.swap(0, 2);
            pixel[3] = 255;
        }
        justnow_core::save_rgba(self.width, self.height, &self.bytes)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    #[test]
    fn bitmap_to_thumbnail_and_png() {
        // A private bitmap exercises the GDI read path without modifying the user's clipboard.
        let mut bits = null_mut();
        let bm = unsafe {
            CreateDIBSection(
                null_mut(),
                &dib(2, 2),
                DIB_RGB_COLORS,
                &mut bits,
                null_mut(),
                0,
            )
        };
        assert!(!bm.is_null() && !bits.is_null());
        let raw = [0u8, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0];
        unsafe { std::ptr::copy_nonoverlapping(raw.as_ptr(), bits.cast(), 16) };
        let preview = thumbnail(bm, 2, 2);
        let pixels = read_pixels(bm, 2, 2).unwrap();
        unsafe {
            DeleteObject(bm);
        }
        assert_eq!(preview.thumbnail.len(), 16);
        assert_eq!(preview.thumb_size, (2, 2));
        let path = pixels.save().unwrap();
        let data = fs::read(&path).unwrap();
        fs::remove_file(&path).unwrap();
        let mut reader = png::Decoder::new(std::io::Cursor::new(data))
            .read_info()
            .unwrap();
        let mut out = [0u8; 16];
        let frame = reader.next_frame(&mut out).unwrap();
        assert_eq!((frame.width, frame.height), (2, 2));
        assert_eq!(
            out,
            [
                255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255
            ]
        );
    }

    #[test]
    fn large_bitmap_rejected_before_allocating() {
        assert!(read_pixels(null_mut(), 10000, 10000).is_err());
    }
}
