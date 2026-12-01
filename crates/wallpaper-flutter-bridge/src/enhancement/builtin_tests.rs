use super::*;
use std::path::PathBuf;

#[test]
fn historic_saved_ids_keep_the_same_spatial_choices() {
    for (id, choice) in [
        ("builtin-fsr1", BuiltinAlgorithm::Spatial),
        ("builtin-anime4k", BuiltinAlgorithm::Illustration),
        ("builtin-lanczos-cas", BuiltinAlgorithm::Texture),
    ] {
        assert_eq!(BuiltinAlgorithm::parse(id), choice);
        assert_eq!(choice.id(), id);
    }
}

#[test]
fn sharpening_limiter_matches_signed_amd_reference_bounds() {
    // Independent double-precision signed form from ffx_fsr1.h lines 748–757.
    // Production uses positive magnitudes. Asymmetric neighborhoods detect the
    // prior swapped-denominator bug that flat-color/edge-energy tests missed.
    fn reference(samples: [[f32; 3]; 5]) -> f64 {
        let [b, d, e, f, h] = samples;
        let mut lobe = -1.0_f64;
        for ch in 0..3 {
            let ring = [b[ch], d[ch], f[ch], h[ch]].map(f64::from);
            let low = ring.into_iter().fold(f64::INFINITY, f64::min);
            let high = ring.into_iter().fold(f64::NEG_INFINITY, f64::max);
            let hit_min = low.min(f64::from(e[ch])) / (4.0 * high);
            let hit_max = (1.0 - high.max(f64::from(e[ch]))) / (4.0 * low - 4.0);
            lobe = lobe.max((-hit_min).max(hit_max));
        }
        -lobe.clamp(-0.1875, 0.0)
    }
    for (ring, center) in [(0.2, 0.3), (0.8, 0.7)] {
        let actual = sharpening_limit([ring; 3], [ring; 3], [center; 3], [ring; 3], [ring; 3]);
        assert!((actual - 0.1875).abs() < 1.0e-6);
    }
    let mut state = 7159_u32;
    for _ in 0..512 {
        let samples = std::array::from_fn::<_, 5, _>(|_| {
            std::array::from_fn(|_| {
                state = state.wrapping_mul(1664525).wrapping_add(1013904223);
                ((state >> 24) as f32 + 1.0) / 258.0
            })
        });
        let [b, d, e, f, h] = samples;
        let actual = f64::from(sharpening_limit(b, d, e, f, h));
        assert!((actual - reference(samples)).abs() < 1.0e-6);
    }
}

#[test]
fn sharpening_handles_black_white_and_keeps_alpha() {
    let job = Job::for_test(PathBuf::from("test-sharpen-boundaries"));
    for color in [[0, 0, 0, 71], [255, 255, 255, 143]] {
        let flat = ImageBuffer::from_pixel(3, 3, Rgba(color));
        assert_eq!(adaptive_sharpen(&flat, 1.0, &job).unwrap(), flat);
    }
    let mut impulse = ImageBuffer::from_pixel(3, 3, Rgba([51, 51, 51, 91]));
    impulse.put_pixel(1, 1, Rgba([77, 77, 77, 123]));
    let sharpened = adaptive_sharpen(&impulse, 1.0, &job).unwrap();
    // Correct limiter .1875, peak 1, noise damping .5: normalized result
    // (77 - 4*.09375*51)/(1 - 4*.09375) = 92.6 -> 93. Old bound gives 81.
    assert_eq!(sharpened.get_pixel(1, 1).0, [93, 93, 93, 123]);
}

#[test]
fn spatial_preserves_flat_colors_and_hits_exact_dimensions() {
    let job = Job::for_test(PathBuf::from("test-flat"));
    let flat = DynamicImage::ImageRgba8(ImageBuffer::from_pixel(40, 30, Rgba([72, 134, 196, 255])));
    let (out, algo) = upscale(&flat, 123, 91, ALGO_SPATIAL, 0.5, &job).unwrap();
    assert_eq!(algo, ALGO_SPATIAL);
    assert_eq!(out.width(), 123);
    assert_eq!(out.height(), 91);
    let rgba = out.to_rgba8();
    assert!(rgba.pixels().all(|p| p.0 == [72, 134, 196, 255]));
}

#[test]
fn spatial_produces_sharper_diagonal_edge_than_bilinear() {
    let job = Job::for_test(PathBuf::from("test-edge"));
    let src = DynamicImage::ImageRgba8(ImageBuffer::from_fn(48, 48, |x, y| {
        if x + y < 48 {
            Rgba([20, 30, 40, 255])
        } else {
            Rgba([230, 220, 210, 255])
        }
    }));
    let (fsr, _) = upscale(&src, 144, 144, ALGO_SPATIAL, 0.5, &job).unwrap();
    let bilinear = src
        .resize_exact(144, 144, image::imageops::FilterType::Triangle)
        .to_rgba8();
    let fsr_rgba = fsr.to_rgba8();

    // Measure edge steepness (sum of max gradient across the diagonal transition).
    let edge_energy = |img: &RgbaImage| -> f64 {
        let mut sum = 0.0;
        for y in 1..img.height() - 1 {
            for x in 1..img.width() - 1 {
                let gx = (f64::from(img.get_pixel(x + 1, y)[0])
                    - f64::from(img.get_pixel(x - 1, y)[0]))
                .abs();
                let gy = (f64::from(img.get_pixel(x, y + 1)[0])
                    - f64::from(img.get_pixel(x, y - 1)[0]))
                .abs();
                sum += gx * gx + gy * gy;
            }
        }
        sum
    };
    assert!(
        edge_energy(&fsr_rgba) > edge_energy(&bilinear) * 1.15,
        "Spatial scaling edge energy should significantly beat bilinear"
    );
}

#[test]
fn auto_classifier_distinguishes_cel_shaded_illustration_from_photo_noise() {
    // Synthetic cel-shaded illustration: large flat regions + crisp dark outline.
    let anime = ImageBuffer::from_fn(128, 128, |x, y| {
        if (x as i32 - 64).abs() <= 1 || (y as i32 - 64).abs() <= 1 {
            Rgba([16, 16, 20, 255])
        } else if x < 64 {
            Rgba([220, 180, 140, 255])
        } else {
            Rgba([90, 150, 210, 255])
        }
    });
    assert_eq!(classify_content(&anime), BuiltinAlgorithm::Illustration);

    // Synthetic smooth photographic landscape gradient with organic tonal roll-off.
    let photo = ImageBuffer::from_fn(128, 128, |x, y| {
        let fx = (x as f32) / 128.0;
        let fy = (y as f32) / 128.0;
        let wave = ((fx * 18.0).sin() * (fy * 14.0).cos() * 24.0) as i32;
        let r = (90 + (fx * 110.0) as i32 + wave).clamp(0, 255) as u8;
        let g = (80 + (fy * 120.0) as i32 + wave / 2).clamp(0, 255) as u8;
        let b = (140 + ((fx + fy) * 45.0) as i32 - wave).clamp(0, 255) as u8;
        Rgba([r, g, b, 255])
    });
    assert_eq!(classify_content(&photo), BuiltinAlgorithm::Spatial);
}

#[test]
fn all_builtin_algorithms_succeed_and_respect_cancellation() {
    let job = Job::for_test(PathBuf::from("test-algos"));
    let src = DynamicImage::ImageRgba8(ImageBuffer::from_fn(32, 24, |x, y| {
        Rgba([(x * 7) as u8, (y * 9) as u8, ((x + y) * 4) as u8, 255])
    }));
    for algo in [ALGO_AUTO, ALGO_SPATIAL, ALGO_ILLUSTRATION, ALGO_TEXTURE] {
        let (out, _) = upscale(&src, 96, 72, algo, 0.4, &job).unwrap();
        assert_eq!((out.width(), out.height()), (96, 72));
    }

    let cancelled = Job::for_test(PathBuf::from("test-cancel"));
    cancelled.cancel();
    assert!(upscale(&src, 96, 72, ALGO_SPATIAL, 0.4, &cancelled).is_err());
}
