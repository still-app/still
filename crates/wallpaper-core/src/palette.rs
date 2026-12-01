use image::{DynamicImage, GenericImageView};

const SAMPLE_GRID: u32 = 24;
const MAX_PALETTE_COLORS: usize = 5;
const BUCKET_COUNT: usize = 8 * 8 * 8;

/// Extracts up to five representative `#rrggbb` hex swatches from `image` by
/// sampling a 24x24 grid into 3-bit-per-channel RGB buckets and averaging each
/// winning bucket's sampled pixels.
pub fn extract_palette(image: &DynamicImage) -> Vec<String> {
    let (width, height) = image.dimensions();
    if width == 0 || height == 0 {
        return Vec::new();
    }

    let cols = width.min(SAMPLE_GRID);
    let rows = height.min(SAMPLE_GRID);
    let mut opaque_buckets = [(0_u32, 0_u32, 0_u32, 0_u32); BUCKET_COUNT];
    let mut fallback_buckets = [(0_u32, 0_u32, 0_u32, 0_u32); BUCKET_COUNT];
    let mut has_opaque = false;

    for gy in 0..rows {
        let y = (((u64::from(gy) * 2 + 1) * u64::from(height)) / (u64::from(rows) * 2))
            .min(u64::from(height - 1)) as u32;
        for gx in 0..cols {
            let x = (((u64::from(gx) * 2 + 1) * u64::from(width)) / (u64::from(cols) * 2))
                .min(u64::from(width - 1)) as u32;
            let [r, g, b, a] = image.get_pixel(x, y).0;
            let index =
                (usize::from(r >> 5) << 6) | (usize::from(g >> 5) << 3) | usize::from(b >> 5);
            let target = if a >= 16 {
                has_opaque = true;
                &mut opaque_buckets[index]
            } else {
                &mut fallback_buckets[index]
            };
            target.0 += 1;
            target.1 += u32::from(r);
            target.2 += u32::from(g);
            target.3 += u32::from(b);
        }
    }

    let buckets = if has_opaque {
        &opaque_buckets
    } else {
        &fallback_buckets
    };

    let mut ranked: Vec<(usize, u32, u32, u32, u32)> = buckets
        .iter()
        .enumerate()
        .filter_map(|(index, &(count, sum_r, sum_g, sum_b))| {
            (count > 0).then_some((index, count, sum_r, sum_g, sum_b))
        })
        .collect();
    ranked.sort_by(|left, right| right.1.cmp(&left.1).then_with(|| left.0.cmp(&right.0)));

    ranked
        .into_iter()
        .take(MAX_PALETTE_COLORS)
        .map(|(_, count, sum_r, sum_g, sum_b)| {
            format!(
                "#{:02x}{:02x}{:02x}",
                sum_r / count,
                sum_g / count,
                sum_b / count
            )
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use image::{ImageBuffer, Rgb, Rgba};

    use super::*;

    #[test]
    fn extracts_dominant_hex_colors_in_descending_frequency() {
        let image = DynamicImage::ImageRgb8(ImageBuffer::from_fn(24, 24, |x, _| {
            if x < 16 {
                Rgb([20, 40, 80])
            } else if x < 22 {
                Rgb([220, 180, 40])
            } else {
                Rgb([180, 30, 50])
            }
        }));

        let palette = extract_palette(&image);
        assert_eq!(palette, vec!["#142850", "#dcb428", "#b41e32"]);
    }

    #[test]
    fn caps_palette_at_five_colors_and_ignores_transparent_pixels() {
        let image = DynamicImage::ImageRgba8(ImageBuffer::from_fn(24, 24, |x, y| {
            if y == 0 {
                return Rgba([0, 0, 0, 0]);
            }
            match x / 4 {
                0 => Rgba([240, 20, 20, 255]),
                1 => Rgba([20, 240, 20, 255]),
                2 => Rgba([20, 20, 240, 255]),
                3 => Rgba([240, 240, 20, 255]),
                4 => Rgba([240, 20, 240, 255]),
                _ => Rgba([20, 240, 240, 255]),
            }
        }));

        let palette = extract_palette(&image);
        assert_eq!(palette.len(), 5);
        assert!(
            palette
                .iter()
                .all(|hex| hex.starts_with('#') && hex.len() == 7)
        );
    }
}
