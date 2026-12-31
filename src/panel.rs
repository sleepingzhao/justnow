use crate::{
    clip::Preview,
    dialog::{BASE, Place, ROW, Surface},
    file_icons,
    files::{Entry, age},
};
use std::{collections::BTreeMap, ffi::c_void};
use windows::{
    Win32::{
        Foundation::HWND,
        Graphics::{
            Direct2D::{Common::*, *},
            DirectWrite::*,
            Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM,
        },
    },
    core::{Result, w},
};
use windows_numerics::Vector2;

pub(crate) const INK: u32 = 0x202124;
pub(crate) const MUTED: u32 = 0x61656d;
pub(crate) const SELECTED: u32 = 0xe4effc;
const ACCENT: u32 = 0x1264ad;
const BRAND: u32 = 0x00796c;
const LINE: u32 = 0xe4e5e8;
const WHITE: u32 = 0xffffff;
const SOFT: u32 = 0xf4f5f7;
const HOVER: u32 = 0xeef4fb;

// Segoe MDL2 Assets for the compact clipboard history list.
// Use the extension only. Painting should never open the file.
pub(crate) fn file_glyph(ext: &str) -> &'static str {
    match ext {
        "pdf" => "\u{ea90}",
        "png" | "jpg" | "jpeg" | "heic" | "webp" | "gif" | "svg" | "bmp" | "tiff" => "\u{e8b9}",
        "mp4" | "mov" | "avi" | "mkv" => "\u{e714}",
        "mp3" | "m4a" | "wav" | "flac" => "\u{e90b}",
        _ => "\u{e8a5}",
    }
}

const TOP: i32 = 142;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Hit {
    Close,
    Reopen,
    Refresh,
    Image,
    Past(u64),
    File(usize),
    Prev,
    Next,
    None,
}

#[derive(Default)]
pub struct Content {
    pub files: Vec<Entry>,
    pub icons: file_icons::Cache,
    pub image: Option<Preview>,
    pub past: Vec<(u64, Preview, std::time::Instant)>,
    pub hover: Option<Hit>,
    pub offset: usize,
    pub confirm: bool,
    pub busy: bool,
    pub scanning: bool,
    pub message: Option<&'static str>,
}

impl Content {
    pub fn count(&self) -> usize {
        self.files.len() + self.past.len()
    }
    pub fn hit(&self, x: i32, y: i32, p: Place) -> Hit {
        if !(0..p.w).contains(&x) || !(0..p.h).contains(&y) {
            return Hit::None;
        }
        let Surface::Panel(rows) = p.surface else {
            return Hit::Reopen;
        };
        let x = x * 96 / p.dpi as i32;
        let y = y * 96 / p.dpi as i32;
        match (x, y) {
            (290..=326, 8..=43) => Hit::Close,
            (255..=289, 8..=43) => Hit::Refresh,
            (14..=321, 53..=108) if self.image.is_some() && !self.busy => Hit::Image,
            (9..=326, TOP..) if y < TOP + ROW * rows as i32 => {
                let k = (y - TOP) as usize / ROW as usize + self.offset;
                if self.busy {
                    Hit::None
                } else if let Some((id, _, _)) = self.past.get(k) {
                    Hit::Past(*id)
                } else if k < self.count() {
                    Hit::File(k - self.past.len())
                } else {
                    Hit::None
                }
            }
            (256..=288, _) if y >= TOP + ROW * rows as i32 && self.offset > 0 => Hit::Prev,
            (290..=325, _) if y >= TOP + ROW * rows as i32 && self.offset + rows < self.count() => {
                Hit::Next
            }
            _ => Hit::None,
        }
    }
}

pub struct Canvas {
    target: ID2D1HwndRenderTarget,
    brush: ID2D1SolidColorBrush,
    fonts: Vec<IDWriteTextFormat>,
    icons: BTreeMap<String, ID2D1Bitmap>,
    pub dimensions: (i32, i32, u32),
}

fn rect(x: f32, y: f32, w: f32, h: f32) -> D2D_RECT_F {
    D2D_RECT_F {
        left: x,
        top: y,
        right: x + w,
        bottom: y + h,
    }
}
fn rgb(hex: u32) -> D2D1_COLOR_F {
    D2D1_COLOR_F {
        r: ((hex >> 16) & 255) as f32 / 255.,
        g: ((hex >> 8) & 255) as f32 / 255.,
        b: (hex & 255) as f32 / 255.,
        a: 1.,
    }
}

impl Canvas {
    pub fn new(hwnd: *mut c_void, p: Place) -> Result<Self> {
        unsafe {
            let factory: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            let target = factory.CreateHwndRenderTarget(
                &D2D1_RENDER_TARGET_PROPERTIES {
                    // A small, event-driven panel needs no persistent GPU resources.
                    r#type: D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                    dpiX: p.dpi as f32,
                    dpiY: p.dpi as f32,
                    ..Default::default()
                },
                &D2D1_HWND_RENDER_TARGET_PROPERTIES {
                    hwnd: HWND(hwnd),
                    pixelSize: D2D_SIZE_U {
                        width: p.w as u32,
                        height: p.h as u32,
                    },
                    ..Default::default()
                },
            )?;
            let brush = target.CreateSolidColorBrush(&rgb(INK), None)?;
            let writer: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let mut fonts = vec![];
            // Brand, file name, metadata, emphasis, clipboard, actions, age, empty state, reopen, badge.
            for (size, bold, align) in [
                (15., true, 0),
                (14., false, 0),
                (12., false, 0),
                (12., true, 0),
                (21., false, 2),
                (15., false, 2),
                (12., false, 1),
                (13., false, 2),
                (13.5, true, 0),
                (10., true, 2),
            ] {
                let family = if matches!(fonts.len(), 4 | 5) {
                    w!("Segoe MDL2 Assets")
                } else if matches!(fonts.len(), 1 | 2 | 3 | 6 | 7) {
                    w!("Microsoft YaHei UI")
                } else {
                    w!("Segoe UI")
                };
                let font = writer.CreateTextFormat(
                    family,
                    None,
                    if bold {
                        DWRITE_FONT_WEIGHT_SEMI_BOLD
                    } else {
                        DWRITE_FONT_WEIGHT_NORMAL
                    },
                    DWRITE_FONT_STYLE_NORMAL,
                    DWRITE_FONT_STRETCH_NORMAL,
                    size,
                    w!("zh-CN"),
                )?;
                font.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)?;
                font.SetTextAlignment(DWRITE_TEXT_ALIGNMENT(align))?;
                font.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER)?;
                let sign = writer.CreateEllipsisTrimmingSign(&font)?;
                font.SetTrimming(
                    &DWRITE_TRIMMING {
                        granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
                        ..Default::default()
                    },
                    &sign,
                )?;
                fonts.push(font);
            }
            Ok(Self {
                target,
                brush,
                fonts,
                icons: BTreeMap::new(),
                dimensions: (p.w, p.h, p.dpi),
            })
        }
    }

    fn fill(&self, r: D2D_RECT_F, radius: f32, color: u32) {
        unsafe {
            self.brush.SetColor(&rgb(color));
            self.target.FillRoundedRectangle(
                &D2D1_ROUNDED_RECT {
                    rect: r,
                    radiusX: radius,
                    radiusY: radius,
                },
                &self.brush,
            );
        }
    }
    fn line(&self, from: (f32, f32), to: (f32, f32), width: f32, c: u32) {
        unsafe {
            self.brush.SetColor(&rgb(c));
            self.target.DrawLine(
                Vector2 {
                    X: from.0,
                    Y: from.1,
                },
                Vector2 { X: to.0, Y: to.1 },
                &self.brush,
                width,
                None,
            )
        }
    }
    fn text(&self, s: &str, r: D2D_RECT_F, font: usize, color: u32) {
        let data: Vec<u16> = s.encode_utf16().collect();
        unsafe {
            self.brush.SetColor(&rgb(color));
            self.target.DrawText(
                &data,
                &self.fonts[font],
                &r,
                &self.brush,
                D2D1_DRAW_TEXT_OPTIONS_CLIP,
                DWRITE_MEASURING_MODE_NATURAL,
            );
        }
    }
    fn image(&self, preview: &Preview, x: f32, y: f32) -> Result<()> {
        let (w, h) = preview.thumb_size;
        if preview.thumbnail.is_empty() {
            self.text("\u{eb9f}", rect(x - 27., y - 21., 54., 42.), 5, ACCENT);
            return Ok(());
        }
        let scale = (40. / w as f32).min(34. / h as f32);
        let width = w as f32 * scale;
        let height = h as f32 * scale;
        unsafe {
            let bmp = self.target.CreateBitmap(
                D2D_SIZE_U {
                    width: w,
                    height: h,
                },
                Some(preview.thumbnail.as_ptr().cast()),
                w * 4,
                &D2D1_BITMAP_PROPERTIES {
                    pixelFormat: D2D1_PIXEL_FORMAT {
                        format: DXGI_FORMAT_B8G8R8A8_UNORM,
                        alphaMode: D2D1_ALPHA_MODE_IGNORE,
                    },
                    dpiX: 96.,
                    dpiY: 96.,
                },
            )?;
            self.target.DrawBitmap(
                &bmp,
                Some(&rect(x - width / 2., y - height / 2., width, height)),
                1.,
                D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
                None,
            );
        }
        Ok(())
    }
    fn file_icon(&mut self, ext: &str, top: f32, cache: &file_icons::Cache) {
        if let Some(icon) = cache.get(ext) {
            if !self.icons.contains_key(ext) {
                let bitmap = unsafe {
                    self.target.CreateBitmap(
                        D2D_SIZE_U {
                            width: icon.side,
                            height: icon.side,
                        },
                        Some(icon.pixels.as_ptr().cast()),
                        icon.side * 4,
                        &D2D1_BITMAP_PROPERTIES {
                            pixelFormat: D2D1_PIXEL_FORMAT {
                                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                                alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
                            },
                            dpiX: 96.,
                            dpiY: 96.,
                        },
                    )
                };
                if let Ok(bitmap) = bitmap {
                    self.icons.insert(ext.to_owned(), bitmap);
                }
            }
            if let Some(bitmap) = self.icons.get(ext) {
                unsafe {
                    self.target.DrawBitmap(
                        bitmap,
                        Some(&rect(23., top + 7., 32., 32.)),
                        1.,
                        D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
                        None,
                    );
                }
                return;
            }
        }
        let (name, ink, paper) = file_icons::badge(ext);
        let bounds = rect(21., top + 7., 36., 32.);
        self.fill(bounds, 7., paper);
        self.text(&name, bounds, 9, ink);
    }
    fn paint_button(&self, view: &Content, p: Place) -> Result<()> {
        let over = view.hover == Some(Hit::Reopen);
        let scale = 96. / p.dpi as f32;
        let width = p.w as f32 * scale;
        let height = p.h as f32 * scale;
        let mid = height / 2.;
        let bg = if over { SELECTED } else { WHITE };
        let border = if over { ACCENT } else { 0xced0d5 };
        unsafe {
            self.target.BeginDraw();
            self.target.Clear(Some(&rgb(bg)));
            self.brush.SetColor(&rgb(border));
            self.target.DrawRectangle(
                &rect(0.5 * scale, 0.5 * scale, width - scale, height - scale),
                &self.brush,
                scale,
                None,
            );
        }
        self.fill(rect(9., mid - 8., 16., 16.), 4., BRAND);
        let arrow = WHITE;
        self.line((13.5, mid + 1.5), (15.5, mid + 3.5), 1.6, arrow);
        self.line((15., mid + 3.5), (20.5, mid - 3.5), 1.6, arrow);
        self.line((15.5, mid - 3.), (21., mid - 3.), 1.6, arrow);
        self.line((20., mid - 3.5), (20., mid + 2.), 1.6, arrow);
        self.text("JustNow", rect(31., 0., width - 32., height), 8, INK);
        unsafe { self.target.EndDraw(None, None) }
    }

    pub fn paint(&mut self, view: &Content, p: Place) -> Result<()> {
        let Surface::Panel(rows) = p.surface else {
            return self.paint_button(view, p);
        };
        let over = view.hover.unwrap_or(Hit::None);
        self.icons.retain(|ext, _| view.icons.get(ext).is_some());
        let bottom = (BASE + rows as i32 * ROW) as f32;
        unsafe {
            self.target.BeginDraw();
            self.target.Clear(Some(&rgb(WHITE)));
        }
        self.fill(rect(17., 15., 22., 22.), 6., BRAND);
        for (a, b) in [
            ((22., 28.), (24., 30.)),
            ((23., 30.), (32., 21.)),
            ((25., 21.), (33., 21.)),
            ((32., 20.), (32., 27.)),
        ] {
            self.line(a, b, 1.9, WHITE);
        }
        self.text("JustNow", rect(47., 7., 145., 36.), 0, INK);
        for (which, x, s) in [
            (Hit::Refresh, 257., "\u{e72c}"),
            (Hit::Close, 292., "\u{e711}"),
        ] {
            if over == which {
                self.fill(rect(x, 11., 30., 30.), 7., SOFT);
            }
            self.text(
                s,
                rect(x, 11., 30., 30.),
                5,
                if over == which { INK } else { MUTED },
            );
        }
        if let Some(image) = view.image.as_ref() {
            self.fill(
                rect(14., 53., 308., 56.),
                10.,
                if over == Hit::Image { SELECTED } else { SOFT },
            );
            let _ = self.image(image, 39., 81.);
            self.text(
                if view.busy {
                    "正在生成图片…"
                } else {
                    "剪贴板图片"
                },
                rect(69., 59., 188., 22.),
                1,
                INK,
            );
            self.text(
                &format!("{} × {}  ·  PNG", image.size.0, image.size.1),
                rect(69., 81., 185., 20.),
                2,
                MUTED,
            );
            self.text("\u{e72a}", rect(282., 63., 32., 36.), 5, ACCENT);
        } else {
            self.fill(rect(14., 53., 308., 56.), 10., SOFT);
            self.text("\u{e77f}", rect(19., 60., 40., 42.), 4, MUTED);
            self.text("剪贴板暂无图片", rect(69., 59., 230., 22.), 1, INK);
            self.text(
                "截图或复制图片后，可在这里选取",
                rect(69., 80., 250., 20.),
                2,
                MUTED,
            );
        }
        self.text(
            if view.past.is_empty() {
                "最近文件"
            } else {
                "最近使用"
            },
            rect(18., 115., 180., 26.),
            3,
            MUTED,
        );
        self.text(
            &format!("{} 项", view.count()),
            rect(230., 115., 87., 26.),
            6,
            MUTED,
        );

        for idx in view.offset..(view.offset + rows).min(view.count()) {
            let top = (TOP + (idx - view.offset) as i32 * ROW) as f32;
            if let Some((id, image, when)) = view.past.get(idx) {
                if over == Hit::Past(*id) {
                    self.fill(rect(9., top, 318., 46.), 8., HOVER);
                }
                let _ = self.image(image, 39., top + 23.);
                self.text(
                    &format!("图片  {} × {}", image.size.0, image.size.1),
                    rect(69., top + 3., 230., 21.),
                    1,
                    INK,
                );
                self.text("剪贴板历史", rect(69., top + 23., 133., 19.), 2, MUTED);
                self.text(
                    &age(when.elapsed()),
                    rect(207., top + 23., 105., 19.),
                    6,
                    MUTED,
                );
                continue;
            }
            let index = idx - view.past.len();
            let file = &view.files[index];
            let active = over == Hit::File(index);
            if active {
                self.fill(rect(9., top, 318., 46.), 8., HOVER)
            }
            self.file_icon(&file.ext(), top, &view.icons);
            self.text(&file.name(), rect(69., top + 3., 243., 21.), 1, INK);
            self.text(&file.origin, rect(69., top + 23., 132., 19.), 2, MUTED);
            self.text(
                &age(file.modified.elapsed().unwrap_or_default()),
                rect(207., top + 23., 105., 19.),
                6,
                MUTED,
            );
        }
        if view.count() == 0 {
            let y = TOP as f32 + rows as f32 * ROW as f32 / 2. - 18.;
            self.text(
                if view.scanning {
                    "正在查找最近文件…"
                } else {
                    "暂无最近文件"
                },
                rect(18., y, 300., 28.),
                7,
                MUTED,
            );
        }
        self.line((15., bottom - 36.5), (321., bottom - 36.5), 1., LINE);
        let scrollable = view.count() > rows;
        let note = match (view.message, over) {
            (Some(m), _) => m.into(),
            (_, Hit::File(idx)) if idx < view.files.len() => {
                view.files[idx].path.display().to_string()
            }
            (_, Hit::Refresh) => "刷新最近文件和剪贴板".into(),
            (_, Hit::Close) => "收起后，点文件框里的 JustNow 展开".into(),
            (_, _) if view.confirm => "点选填入路径，在原窗口确认".into(),
            _ => "点选即可打开文件".into(),
        };
        self.text(
            &note,
            rect(18., bottom - 34., if scrollable { 232. } else { 300. }, 30.),
            2,
            if view.message.is_some() {
                ACCENT
            } else {
                MUTED
            },
        );
        if scrollable {
            for (x, g, enable) in [
                (256., "\u{e70e}", view.offset > 0),
                (290., "\u{e70d}", view.offset + rows < view.count()),
            ] {
                self.text(
                    g,
                    rect(x, bottom - 35., 30., 32.),
                    5,
                    if enable { ACCENT } else { LINE },
                );
            }
        }
        unsafe {
            self.brush.SetColor(&rgb(0xd0d2d7));
            self.target
                .DrawRectangle(&rect(0.5, 0.5, 335., bottom - 1.), &self.brush, 1., None);
            self.target.EndDraw(None, None)
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reopen_is_only_active_inside_its_bounds() {
        let p = Place {
            x: 40,
            y: 75,
            w: 141,
            h: 36,
            dpi: 144,
            surface: Surface::Reopen,
        };
        let view = Content::default();
        assert_eq!(view.hit(5, 5, p), Hit::Reopen);
        assert_eq!(view.hit(140, 35, p), Hit::Reopen);
        assert_eq!(view.hit(141, 17, p), Hit::None);
        assert_eq!(view.hit(-1, 20, p), Hit::None);
        assert_eq!(view.hit(75, 36, p), Hit::None);
    }

    #[test]
    fn hit_testing_scales_and_scrolls() {
        let place = Place {
            x: 0,
            y: 0,
            w: 504,
            h: 555,
            dpi: 144,
            surface: Surface::Panel(4),
        };
        let mut view = Content::default();
        for i in 0..10 {
            view.files.push(Entry {
                path: format!("file-{i}.txt").into(),
                origin: "下载".into(),
                modified: std::time::SystemTime::now(),
            });
        }
        view.past.push((
            73,
            crate::clip::preview_pixels(1, 1, &[1, 2, 3, 255]),
            std::time::Instant::now(),
        ));
        assert_eq!(view.hit(150, 243, place), Hit::Past(73));
        assert_eq!(view.hit(150, 313, place), Hit::File(0));
        view.past.clear();
        assert_eq!(view.hit(150, 243, place), Hit::File(0));
        view.offset = 2;
        assert_eq!(view.hit(150, 243, place), Hit::File(2));
        assert_eq!(view.hit(460, 528, place), Hit::Next);
        assert_eq!(view.hit(406, 528, place), Hit::Prev);
        assert_eq!(view.hit(150, 125, place), Hit::None);
        view.busy = true;
        assert_eq!(view.hit(150, 243, place), Hit::None);
        assert_eq!(view.hit(456, 36, place), Hit::Close);
    }
}
