//! Resolve types, never paths. Keep Shell calls and COM objects off the paint thread.
use std::collections::{BTreeMap, BTreeSet};

#[derive(PartialEq, Eq)]
pub(crate) struct Icon {
    pub side: u32,
    pub pixels: Vec<u8>,
}

pub(crate) type Batch = Vec<(String, Option<Icon>)>;
const LIMIT: usize = 64;

#[derive(Default)]
pub(crate) struct Cache {
    entries: BTreeMap<String, Option<Icon>>,
    loading: bool,
}

fn safe_extension(ext: &str) -> bool {
    (1..=32).contains(&ext.len())
        && ext
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'_' | b'-'))
}

impl Cache {
    pub fn get(&self, ext: &str) -> Option<&Icon> {
        self.entries.get(ext)?.as_ref()
    }

    pub fn request(&mut self, extensions: impl Iterator<Item = String>) -> Vec<String> {
        if self.loading {
            return Vec::new();
        }
        let types: BTreeSet<_> = extensions.filter(|ext| safe_extension(ext)).collect();
        if self.entries.len() + types.len() > LIMIT {
            self.entries.retain(|ext, _| types.contains(ext));
        }
        let missing: Vec<_> = types
            .into_iter()
            .filter(|ext| !self.entries.contains_key(ext))
            .take(LIMIT - self.entries.len())
            .collect();
        self.loading = !missing.is_empty();
        missing
    }

    pub fn complete(&mut self, icons: Batch) {
        self.entries.extend(icons);
        self.loading = false;
    }
}

// These badges also cover unassociated types and the initial async lookup.
pub(crate) fn badge(ext: &str) -> (String, u32, u32) {
    let (label, ink, paper) = match ext {
        "doc" | "docx" | "docm" | "odt" | "rtf" => ("DOC", 0x205cb0, 0xe6effd),
        "xls" | "xlsx" | "xlsm" | "ods" => ("XLS", 0x137445, 0xddf3e9),
        "csv" | "tsv" => (ext, 0x137445, 0xddf3e9),
        "ppt" | "pptx" | "pptm" | "odp" => ("PPT", 0xb44720, 0xffe9df),
        "pdf" => ("PDF", 0xc22b34, 0xffe6e7),
        "zip" | "rar" | "7z" | "gz" | "tar" | "xz" | "bz2" => (ext, 0x8a5307, 0xffefcc),
        "jpg" | "jpeg" | "png" | "gif" | "bmp" | "tif" | "tiff" | "svg" | "heic" | "webp" => {
            (ext, 0x086d83, 0xdef4fa)
        }
        "mp3" | "wav" | "flac" | "m4a" | "mp4" | "mov" | "avi" | "mkv" => (ext, 0x7542ad, 0xf1e8fd),
        _ if safe_extension(ext) => (ext, 0x465873, 0xe9eef6),
        _ => ("FILE", 0x465873, 0xe9eef6),
    };
    (
        label
            .chars()
            .take(4)
            .collect::<String>()
            .to_ascii_uppercase(),
        ink,
        paper,
    )
}

#[cfg(windows)]
pub(crate) use native::load;

#[cfg(windows)]
mod native {
    use super::{Batch, Icon};
    use windows::{
        Win32::{
            Graphics::Imaging::*,
            Storage::FileSystem::FILE_ATTRIBUTE_NORMAL,
            System::Com::*,
            UI::{
                Shell::{
                    SHFILEINFOW, SHGFI_ICON, SHGFI_LARGEICON, SHGFI_USEFILEATTRIBUTES,
                    SHGetFileInfoW,
                },
                WindowsAndMessaging::{DestroyIcon, HICON},
            },
        },
        core::PCWSTR,
    };

    struct OwnedIcon(HICON);
    impl Drop for OwnedIcon {
        fn drop(&mut self) {
            unsafe {
                let _ = DestroyIcon(self.0);
            }
        }
    }

    fn lookup(ext: &str) -> Option<(i32, OwnedIcon)> {
        let mut info = SHFILEINFOW::default();
        let suffix = crate::wide(&format!(".{ext}"));
        // SHGFI_USEFILEATTRIBUTES requests the association without fetching
        // the actual file, including when it is an online-only placeholder.
        let ok = unsafe {
            SHGetFileInfoW(
                PCWSTR(suffix.as_ptr()),
                FILE_ATTRIBUTE_NORMAL,
                Some(&mut info),
                size_of::<SHFILEINFOW>() as u32,
                SHGFI_ICON | SHGFI_LARGEICON | SHGFI_USEFILEATTRIBUTES,
            )
        };
        if info.hIcon.is_invalid() {
            return None;
        }
        (ok != 0).then_some((info.iIcon, OwnedIcon(info.hIcon)))
    }

    fn decode(factory: &IWICImagingFactory, icon: OwnedIcon) -> Option<Icon> {
        unsafe {
            let bitmap = factory.CreateBitmapFromHICON(icon.0).ok()?;
            let source = WICConvertBitmapSource(&GUID_WICPixelFormat32bppPBGRA, &bitmap).ok()?;
            let (mut side, mut height) = (0, 0);
            source.GetSize(&mut side, &mut height).ok()?;
            if side != height || !(1..=128).contains(&side) {
                return None;
            }
            let mut pixels = vec![0; (side * side * 4) as usize];
            source
                .CopyPixels(std::ptr::null(), side * 4, &mut pixels)
                .ok()?;
            pixels
                .as_chunks::<4>()
                .0
                .iter()
                .any(|px| px[3] != 0)
                .then_some(Icon { side, pixels })
        }
    }

    pub(crate) fn load(extensions: Vec<String>) -> Batch {
        unsafe {
            if CoInitializeEx(None, COINIT_APARTMENTTHREADED).is_err() {
                return extensions.into_iter().map(|ext| (ext, None)).collect();
            }
            let factory: Option<IWICImagingFactory> =
                CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok();
            // Some associations have their own index but still return the
            // same blank document. Compare the decoded image in that case.
            let unknown = lookup("justnow-unassociated-73fa");
            let generic = unknown.as_ref().map(|(index, _)| *index);
            let blank = unknown.and_then(|(_, handle)| decode(factory.as_ref()?, handle));
            let icons = extensions
                .into_iter()
                .map(|ext| {
                    let icon = lookup(&ext)
                        .filter(|(index, _)| Some(*index) != generic)
                        .and_then(|(_, handle)| decode(factory.as_ref()?, handle))
                        .filter(|icon| Some(icon) != blank.as_ref());
                    (ext, icon)
                })
                .collect();
            drop(factory);
            CoUninitialize();
            icons
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn shell_icons_have_visible_pixels_and_unknown_types_fall_back() {
        let batch = load(
            ["justnow-unassociated-73fa", "exe", "txt", "zip"]
                .map(String::from)
                .into(),
        );
        assert!(batch[0].1.is_none());
        let icon = batch
            .iter()
            .find_map(|(_, image)| image.as_ref())
            .expect("Windows Shell type icon");
        assert_eq!(icon.pixels.len(), (icon.side * icon.side * 4) as usize);
        assert!(icon.pixels.as_chunks::<4>().0.iter().any(|p| p[3] != 0));
    }

    #[test]
    fn type_badges_are_distinct_even_without_associations() {
        let labels = [
            "pdf", "docx", "xlsx", "pptx", "zip", "txt", "png", "mp4", "custom", "",
        ]
        .map(badge);
        assert_eq!(
            labels.each_ref().map(|b| b.0.as_str()),
            [
                "PDF", "DOC", "XLS", "PPT", "ZIP", "TXT", "PNG", "MP4", "CUST", "FILE"
            ]
        );
        assert_eq!(
            labels[..5]
                .iter()
                .map(|b| b.1)
                .collect::<BTreeSet<_>>()
                .len(),
            5
        );
    }

    #[test]
    fn lookup_only_requests_new_extensions_and_preserves_row_identity() {
        let mut cache = Cache::default();
        let request = cache.request(
            ["xlsx", "pdf", "pdf", "", "C:/x", "foo.bar", "../", "x:y"]
                .into_iter()
                .map(String::from),
        );
        assert_eq!(request, ["pdf", "xlsx"]);
        assert!(cache.request(["txt".into()].into_iter()).is_empty());
        cache.complete(vec![
            (
                "pdf".into(),
                Some(Icon {
                    side: 1,
                    pixels: vec![0, 0, 255, 255],
                }),
            ),
            ("xlsx".into(), None),
        ]);
        assert_eq!(
            cache.request(["xlsx", "txt", "pdf"].into_iter().map(String::from)),
            ["txt"]
        );
        assert!(cache.get("xlsx").is_none());
        let pdf = cache.get("pdf").unwrap();
        assert_eq!(pdf.side, 1);
        assert_eq!(pdf.pixels, [0, 0, 255, 255]);
    }

    #[test]
    fn cache_stays_bounded_across_many_dialogs() {
        let mut cache = Cache::default();
        for n in 0..80 {
            let query = cache.request((0..10).map(|i| format!("ext{n}_{i}")));
            assert_eq!(query.len(), 10);
            cache.complete(query.into_iter().map(|ext| (ext, None)).collect());
            assert!(cache.entries.len() <= LIMIT);
        }
    }
}
