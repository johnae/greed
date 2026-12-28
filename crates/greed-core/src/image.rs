//! Images the editor can show: in a note, a file preview, or from a program
//! in a terminal. Each is kept as PNG, whatever it came as, which is what
//! clients send on to the terminal they draw in.

use std::collections::HashMap;
use std::io::{Cursor, Read};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use serde::{Deserialize, Serialize};

#[derive(
    Debug, Clone, Copy, Default, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize,
)]
pub struct ImageId(pub u64);

impl ImageId {
    /// A new id, unique in this process, so images from terminals and
    /// plugins never clash.
    pub fn next() -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        ImageId(NEXT.fetch_add(1, Ordering::Relaxed))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Image {
    pub id: ImageId,
    pub png: Arc<[u8]>,
    /// In pixels.
    pub width: u32,
    pub height: u32,
}

#[derive(Debug)]
pub enum Error {
    /// Not a PNG, JPEG or GIF, or a broken one.
    Decode(String),
    TooBig {
        width: u32,
        height: u32,
    },
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::Decode(why) => write!(f, "can't read the image: {why}"),
            Error::TooBig { width, height } => {
                write!(f, "the image is too big ({width}x{height} pixels)")
            }
        }
    }
}

impl std::error::Error for Error {}

/// The most pixels along either side an image may have.
const MAX_SIDE: u32 = 10_000;

/// How well a JPEG keeps what it shows, of 100: high enough that the text
/// in a screenshot stays sharp.
const JPEG_QUALITY: u8 = 85;

/// How much of a file tells what kind it is.
const KIND_BYTES: u64 = 64;

/// The bytes of an image file, or only its first few when it's something
/// else: Markdown can name a big video where an image goes.
pub fn file_bytes(mut file: impl Read) -> std::io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    file.by_ref().take(KIND_BYTES).read_to_end(&mut bytes)?;
    if image::guess_format(&bytes).is_ok() {
        file.read_to_end(&mut bytes)?;
    }
    Ok(bytes)
}

impl Image {
    /// An image from the bytes of a PNG, JPEG or GIF file (a GIF's first
    /// frame).
    pub fn from_file_bytes(bytes: &[u8]) -> Result<Self, Error> {
        let format = image::guess_format(bytes).map_err(|e| Error::Decode(e.to_string()))?;
        if format == image::ImageFormat::Png {
            let (width, height) = image::ImageReader::with_format(Cursor::new(bytes), format)
                .into_dimensions()
                .map_err(|e| Error::Decode(e.to_string()))?;
            check(width, height)?;
            return Ok(Self::new(bytes.into(), width, height));
        }
        let decoded = image::load_from_memory_with_format(bytes, format)
            .map_err(|e| Error::Decode(e.to_string()))?;
        Self::from_rgba(&decoded.into_rgba8())
    }

    /// An image from the bytes of a PNG, JPEG or GIF file, scaled down to
    /// at most `longest` pixels along either side when it's bigger, as a
    /// phone's photo for a model that reads it.
    pub fn fitted(bytes: &[u8], longest: u32) -> Result<Self, Error> {
        let format = image::guess_format(bytes).map_err(|e| Error::Decode(e.to_string()))?;
        let (width, height) = image::ImageReader::with_format(Cursor::new(bytes), format)
            .into_dimensions()
            .map_err(|e| Error::Decode(e.to_string()))?;
        let longest = longest.max(1);
        if width.max(height) <= longest {
            return Self::from_file_bytes(bytes);
        }
        let decoded = image::load_from_memory_with_format(bytes, format)
            .map_err(|e| Error::Decode(e.to_string()))?;
        let scaled = decoded.resize(longest, longest, image::imageops::FilterType::Triangle);
        Self::from_rgba(&scaled.into_rgba8())
    }

    /// The bytes of a PNG, JPEG or GIF file as a JPEG, scaled down like
    /// [`Image::fitted`]: a photo much smaller than as a PNG. What's
    /// see-through turns white.
    pub fn jpeg(bytes: &[u8], longest: u32) -> Result<Vec<u8>, Error> {
        let fitted = Self::fitted(bytes, longest)?;
        let pixels = image::load_from_memory_with_format(&fitted.png, image::ImageFormat::Png)
            .map_err(|e| Error::Decode(e.to_string()))?
            .into_rgba8();
        let mut ground =
            image::RgbaImage::from_pixel(fitted.width, fitted.height, image::Rgba([255; 4]));
        image::imageops::overlay(&mut ground, &pixels, 0, 0);
        let mut jpeg = Vec::new();
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut jpeg, JPEG_QUALITY)
            .encode_image(&image::DynamicImage::ImageRgba8(ground).into_rgb8())
            .map_err(|e| Error::Decode(e.to_string()))?;
        Ok(jpeg)
    }

    /// An image from raw pixels, `channels` (3 or 4) bytes each.
    pub fn from_pixels(width: u32, height: u32, channels: u8, data: &[u8]) -> Result<Self, Error> {
        check(width, height)?;
        let expected = u64::from(width) * u64::from(height) * u64::from(channels);
        if data.len() as u64 != expected {
            return Err(Error::Decode(format!(
                "{} bytes for {width}x{height} pixels of {channels} bytes each",
                data.len()
            )));
        }
        let rgba = match channels {
            3 => image::RgbImage::from_raw(width, height, data.to_vec())
                .map(|rgb| image::DynamicImage::ImageRgb8(rgb).into_rgba8()),
            4 => image::RgbaImage::from_raw(width, height, data.to_vec()),
            _ => None,
        }
        .ok_or_else(|| Error::Decode(format!("{channels} bytes per pixel")))?;
        Self::from_rgba(&rgba)
    }

    fn from_rgba(rgba: &image::RgbaImage) -> Result<Self, Error> {
        check(rgba.width(), rgba.height())?;
        let mut png = Vec::new();
        rgba.write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
            .map_err(|e| Error::Decode(e.to_string()))?;
        Ok(Self::new(png.into(), rgba.width(), rgba.height()))
    }

    fn new(png: Arc<[u8]>, width: u32, height: u32) -> Self {
        Self {
            id: ImageId::next(),
            png,
            width,
            height,
        }
    }

    /// How many cells it covers at its own size, for cells `cell` pixels
    /// wide and high, at least one each way.
    pub fn cells(&self, cell: (u16, u16)) -> (u16, u16) {
        let across = |pixels: u32, size: u16| {
            u16::try_from(pixels.div_ceil(u32::from(size.max(1))).max(1)).unwrap_or(u16::MAX)
        };
        (across(self.width, cell.0), across(self.height, cell.1))
    }
}

fn check(width: u32, height: u32) -> Result<(), Error> {
    if width == 0 || height == 0 || width > MAX_SIDE || height > MAX_SIDE {
        return Err(Error::TooBig { width, height });
    }
    Ok(())
}

/// The images the editor knows, by id.
#[derive(Debug, Default)]
pub struct Images {
    images: HashMap<ImageId, Arc<Image>>,
}

impl Images {
    pub fn insert(&mut self, image: Arc<Image>) -> ImageId {
        let id = image.id;
        self.images.insert(id, image);
        id
    }

    pub fn get(&self, id: ImageId) -> Option<&Arc<Image>> {
        self.images.get(&id)
    }

    pub fn contains(&self, id: ImageId) -> bool {
        self.images.contains_key(&id)
    }

    pub fn remove(&mut self, id: ImageId) {
        self.images.remove(&id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pixels_become_a_png_of_the_same_size() {
        let image = Image::from_pixels(2, 1, 3, &[255, 0, 0, 0, 255, 0]).unwrap();
        assert_eq!((image.width, image.height), (2, 1));
        let again = Image::from_file_bytes(&image.png).unwrap();
        assert_eq!((again.width, again.height), (2, 1));
        assert_ne!(again.id, image.id);
        assert!(
            Image::from_pixels(2, 2, 3, &[0; 6]).is_err(),
            "too few bytes"
        );
        assert!(Image::from_file_bytes(b"not an image").is_err());
    }

    #[test]
    fn a_file_that_is_no_image_is_not_read_whole() {
        let mut png = Image::from_pixels(2, 1, 3, &[0; 6]).unwrap().png.to_vec();
        png.resize(5000, 0);
        assert_eq!(file_bytes(&*png).unwrap(), png);
        let video = [b"\0\0\0\x20ftypisom".as_slice(), &[0; 5000]].concat();
        assert!(file_bytes(&*video).unwrap().len() < 100);
    }

    #[test]
    fn a_big_image_is_fitted_and_a_small_one_kept() {
        let big = Image::from_pixels(400, 200, 3, &vec![90; 400 * 200 * 3]).unwrap();
        let fitted = Image::fitted(&big.png, 100).unwrap();
        assert_eq!((fitted.width, fitted.height), (100, 50));
        let kept = Image::fitted(&big.png, 1000).unwrap();
        assert_eq!((kept.width, kept.height), (400, 200));
        assert_eq!(kept.png, big.png, "a PNG that fits stays as it was");
        assert!(Image::fitted(b"not an image", 100).is_err());
    }

    #[test]
    fn an_image_as_a_jpeg_is_scaled_down_and_white_where_it_was_clear() {
        let clear = Image::from_pixels(40, 20, 4, &[0; 40 * 20 * 4]).unwrap();
        let jpeg = Image::jpeg(&clear.png, 10).unwrap();
        let read = image::load_from_memory_with_format(&jpeg, image::ImageFormat::Jpeg)
            .unwrap()
            .into_rgb8();
        assert_eq!(read.dimensions(), (10, 5));
        assert_eq!(read.get_pixel(5, 2), &image::Rgb([255; 3]));
        assert!(Image::jpeg(b"not an image", 10).is_err());
    }

    #[test]
    fn an_image_covers_whole_cells() {
        let image = Image::from_pixels(25, 33, 4, &[0; 25 * 33 * 4]).unwrap();
        assert_eq!(image.cells((10, 20)), (3, 2));
        assert_eq!(image.cells((0, 0)), (25, 33));
    }
}
