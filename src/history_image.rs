//! Clipboard pixels are top-down BGRA. Publish one PNG and one conventional
//! bottom-up BI_RGB DIB from the same snapshot, without creating a file.
use crate::history::MAX_PIXELS;
use std::io::Write;

pub(crate) struct Screenshot<'a> {
    width: u32,
    height: u32,
    bgra: &'a [u8],
}

impl<'a> Screenshot<'a> {
    pub fn new(width: u32, height: u32, bgra: &'a [u8]) -> Option<Self> {
        let pixels = u64::from(width) * u64::from(height);
        if pixels == 0 || pixels > MAX_PIXELS || pixels * 4 != bgra.len() as u64 {
            return None;
        }
        Some(Self {
            width,
            height,
            bgra,
        })
    }

    pub fn dib(&self) -> Vec<u8> {
        let mut data = Vec::with_capacity(40 + self.bgra.len());
        data.extend_from_slice(&40u32.to_le_bytes());
        data.extend_from_slice(&self.width.to_le_bytes());
        data.extend_from_slice(&self.height.to_le_bytes());
        data.extend_from_slice(&1u16.to_le_bytes());
        data.extend_from_slice(&32u16.to_le_bytes());
        data.extend_from_slice(&0u32.to_le_bytes()); // BI_RGB
        data.extend_from_slice(&(self.bgra.len() as u32).to_le_bytes());
        data.resize(40, 0);
        for row in self.bgra.chunks_exact(self.width as usize * 4).rev() {
            data.extend_from_slice(row);
        }
        data
    }

    pub fn png(&self) -> Result<Vec<u8>, png::EncodingError> {
        let mut data = Vec::new();
        let mut encoder = png::Encoder::new(&mut data, self.width, self.height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        let mut writer = encoder.write_header()?;
        let mut stream = writer.stream_writer()?;
        // Only keep a single extra line of decoded pixels, even for 4K captures.
        let mut rgba = vec![0; self.width as usize * 4];
        for row in self.bgra.chunks_exact(rgba.len()) {
            rgba.copy_from_slice(row);
            for pixel in rgba.as_chunks_mut::<4>().0 {
                pixel.swap(0, 2);
            }
            stream.write_all(&rgba)?;
        }
        stream.finish()?;
        writer.finish()?;
        Ok(data)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn png_and_positive_height_dib_represent_the_same_capture() {
        let bgra = [3, 2, 1, 255, 6, 5, 4, 255, 9, 8, 7, 255, 12, 11, 10, 255];
        let image = Screenshot::new(2, 2, &bgra).unwrap();
        let dib = image.dib();
        assert_eq!(&dib[0..4], &40u32.to_le_bytes());
        assert_eq!(&dib[4..8], &2u32.to_le_bytes());
        assert_eq!(&dib[8..12], &2i32.to_le_bytes());
        assert_eq!(&dib[12..20], &[1, 0, 32, 0, 0, 0, 0, 0]);
        assert_eq!(&dib[20..24], &16u32.to_le_bytes());
        assert_eq!(&dib[40..48], &bgra[8..]);
        assert_eq!(&dib[48..], &bgra[..8]);

        let png = image.png().unwrap();
        let mut reader = png::Decoder::new(std::io::Cursor::new(png))
            .read_info()
            .unwrap();
        let mut rgba = [0; 16];
        let info = reader.next_frame(&mut rgba).unwrap();
        assert_eq!(
            (info.width, info.height, info.color_type),
            (2, 2, png::ColorType::Rgba)
        );
        assert_eq!(
            rgba,
            [1, 2, 3, 255, 4, 5, 6, 255, 7, 8, 9, 255, 10, 11, 12, 255]
        );
    }

    #[test]
    fn desktop_capture_round_trips_across_png_chunks() {
        let (width, height) = (1920u32, 1080u32);
        let mut pixels = Vec::with_capacity((width * height * 4) as usize);
        for y in 0..height {
            for x in 0..width {
                pixels.extend_from_slice(&[x as u8, y as u8, (x ^ y) as u8, 255]);
            }
        }
        let png = Screenshot::new(width, height, &pixels)
            .unwrap()
            .png()
            .unwrap();
        let mut reader = png::Decoder::new(std::io::Cursor::new(png))
            .read_info()
            .unwrap();
        let mut decoded = vec![0; pixels.len()];
        let info = reader.next_frame(&mut decoded).unwrap();
        assert_eq!((info.width, info.height), (width, height));
        for pixel in decoded.as_chunks_mut::<4>().0 {
            pixel.swap(0, 2);
        }
        assert!(decoded == pixels);
    }

    #[test]
    fn skip_invalid_snapshots_before_touching_the_clipboard() {
        assert!(Screenshot::new(0, 1, &[]).is_none());
        assert!(Screenshot::new(2, 1, &[0; 4]).is_none());
        assert!(Screenshot::new(u32::MAX, u32::MAX, &[]).is_none());
    }
}
