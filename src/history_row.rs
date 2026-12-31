//! Pointer targets are tied to an entry, never to its position within the list.
use std::{ops::Range, path::PathBuf};

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Key {
    Clip(u64),
    File(PathBuf),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Hit {
    Paste(Key),
    Favorite(u64),
}

impl Key {
    // LB_GETITEMRECT and WM_DRAWITEM both give us client pixels. Use the
    // same right edge for drawing and hit testing, even with a scrollbar.
    pub fn star(&self, right: i32, dpi: i32) -> Option<Range<i32>> {
        match self {
            Self::Clip(_) => Some(right - 40 * dpi / 96..right),
            Self::File(_) => None,
        }
    }

    pub fn hit(&self, x: i32, right: i32, dpi: i32) -> Hit {
        if let Self::Clip(id) = self
            && self.star(right, dpi).is_some_and(|r| r.contains(&x))
        {
            return Hit::Favorite(*id);
        }
        Hit::Paste(self.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn star_after_timestamp_scales_with_row() {
        let clip = Key::Clip(7);
        for (dpi, right, boundary) in [
            (96, 366, 326),
            (120, 440, 390),
            (144, 523, 463),
            (192, 700, 620),
        ] {
            assert_eq!(clip.star(right, dpi), Some(boundary..right));
            assert_eq!(clip.hit(boundary - 1, right, dpi), Hit::Paste(clip.clone()));
            assert_eq!(clip.hit(boundary, right, dpi), Hit::Favorite(7));
            assert_eq!(clip.hit(right - 1, right, dpi), Hit::Favorite(7));
        }
    }

    #[test]
    fn moving_between_targets_or_rows_cancels_the_press() {
        let star = Key::Clip(7).hit(340, 366, 96);
        assert_ne!(Key::Clip(7).hit(70, 366, 96), star);
        assert_ne!(Key::Clip(9).hit(340, 366, 96), star);
        let file = Key::File("sample.pdf".into());
        assert!(file.star(366, 96).is_none());
        assert_eq!(file.hit(340, 366, 96), Hit::Paste(file));
    }
}
