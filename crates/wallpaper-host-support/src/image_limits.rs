use image::ImageReader;
use std::io::Cursor;

pub const MAX_OUTPUT_PIXELS: u64 = 36_000_000;
pub const MAX_INPUT_PIXELS: u64 = 150_000_000;
pub const MAX_INPUT_EDGE: u32 = 32_768;
pub const MAX_INPUT_BYTES: u64 = 200 * 1024 * 1024;

pub fn image_reader(bytes: &[u8]) -> Result<ImageReader<Cursor<&[u8]>>, String> {
    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|e| e.to_string())?;
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(768 * 1024 * 1024);
    limits.max_image_width = Some(MAX_INPUT_EDGE);
    limits.max_image_height = Some(MAX_INPUT_EDGE);
    reader.limits(limits);
    Ok(reader)
}

pub fn valid_dimensions(width: u32, height: u32) -> bool {
    width > 0
        && height > 0
        && width <= 16_384
        && height <= 16_384
        && u64::from(width) * u64::from(height) <= MAX_OUTPUT_PIXELS
}

pub fn valid_input_dimensions(width: u32, height: u32) -> bool {
    width > 0
        && height > 0
        && width <= MAX_INPUT_EDGE
        && height <= MAX_INPUT_EDGE
        && u64::from(width) * u64::from(height) <= MAX_INPUT_PIXELS
}
