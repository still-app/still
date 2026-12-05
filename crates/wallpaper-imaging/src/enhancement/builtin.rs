//! CPU spatial image scaling and sharpening; no neural inference or generation.
//!
//! Edge-adaptive scaling, illustration line processing and anti-ringing Lanczos
//! run in pure Rust on CPU. These custom pipelines do not claim equivalence to
//! the complete AMD FSR or Anime4K implementations. The sharpening limiter is
//! adapted from AMD FSR1; its notice is retained in AMD-FSR-LICENSE.txt.

use super::{
    jobs::Job,
    resample::{resize_lanczos3_parallel, worker_threads},
};
use image::{DynamicImage, ImageBuffer, Rgba, RgbaImage};
use std::sync::atomic::{AtomicBool, Ordering};

/// Built-in algorithm identifiers stored in `Configuration::model` when
/// `Configuration::execution == Execution::Builtin`. Historical identifier values
/// remain unchanged so existing saved choices continue selecting the same pipeline.
pub const ALGO_AUTO: &str = "builtin-auto";
pub const ALGO_SPATIAL: &str = "builtin-fsr1";
pub const ALGO_ILLUSTRATION: &str = "builtin-anime4k";
pub const ALGO_TEXTURE: &str = "builtin-lanczos-cas";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BuiltinAlgorithm {
    Auto,
    Spatial,
    Illustration,
    Texture,
}

impl BuiltinAlgorithm {
    pub fn parse(model: &str) -> Self {
        match model.trim() {
            "" | ALGO_AUTO => Self::Auto,
            ALGO_SPATIAL => Self::Spatial,
            ALGO_ILLUSTRATION => Self::Illustration,
            ALGO_TEXTURE => Self::Texture,
            _ => Self::Auto,
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            Self::Auto => ALGO_AUTO,
            Self::Spatial => ALGO_SPATIAL,
            Self::Illustration => ALGO_ILLUSTRATION,
            Self::Texture => ALGO_TEXTURE,
        }
    }
}

/// Fast content classifier used by `BuiltinAlgorithm::Auto` to pick between
/// illustration line processing, edge-adaptive spatial scaling, and
/// anti-ringing Lanczos3 with adaptive sharpening.
pub fn classify_content(image: &RgbaImage) -> BuiltinAlgorithm {
    let (w, h) = image.dimensions();
    if w < 16 || h < 16 {
        return BuiltinAlgorithm::Spatial;
    }
    let step_x = (w / 64).max(1);
    let step_y = (h / 64).max(1);
    let mut total = 0u32;
    let mut flat = 0u32;
    let mut medium = 0u32;
    let mut sharp_edge = 0u32;
    let mut high_freq = 0u32;

    let luma_at = |x: u32, y: u32| -> f32 {
        let p = image.get_pixel(x.min(w - 1), y.min(h - 1)).0;
        0.25 * f32::from(p[0]) + 0.50 * f32::from(p[1]) + 0.25 * f32::from(p[2])
    };

    let mut y = 1;
    while y + 1 < h {
        let mut x = 1;
        while x + 1 < w {
            let c = luma_at(x, y);
            let l = luma_at(x - 1, y);
            let r = luma_at(x + 1, y);
            let u = luma_at(x, y - 1);
            let d = luma_at(x, y + 1);
            let gx = (r - l).abs();
            let gy = (d - u).abs();
            let grad = gx.max(gy);
            let lap = (l + r + u + d - 4.0 * c).abs();
            total += 1;
            if grad < 2.5 {
                flat += 1;
            } else if grad > 28.0 {
                sharp_edge += 1;
            } else {
                medium += 1;
            }
            if lap > 22.0 && grad < 18.0 {
                high_freq += 1;
            }
            x += step_x;
        }
        y += step_y;
    }

    if total == 0 {
        return BuiltinAlgorithm::Spatial;
    }
    let flat_ratio = (flat as f32) / (total as f32);
    let edge_density = (sharp_edge as f32) / (total as f32);
    let non_flat = (sharp_edge + medium).max(1);
    let sharp_edge_ratio = (sharp_edge as f32) / (non_flat as f32);
    let fine_noise_ratio = (high_freq as f32) / (total as f32);

    if flat_ratio > 0.55 && edge_density > 0.015 && sharp_edge_ratio > 0.45 {
        BuiltinAlgorithm::Illustration
    } else if fine_noise_ratio > 0.30 {
        BuiltinAlgorithm::Texture
    } else {
        BuiltinAlgorithm::Spatial
    }
}

/// Upscale `source` to exact dimensions `(target_w, target_h)` using the
/// selected CPU spatial algorithm.
///
/// Returns `(upscaled_image, resolved_algorithm_id)`.
pub fn upscale(
    source: &DynamicImage,
    target_w: u32,
    target_h: u32,
    model: &str,
    detail_strength: f32,
    job: &Job,
) -> Result<(DynamicImage, &'static str), String> {
    if target_w == 0 || target_h == 0 {
        return Err("Target upscale dimensions must be positive".into());
    }
    let src = source.to_rgba8();
    let (sw, sh) = src.dimensions();
    if sw == target_w && sh == target_h {
        return Ok((
            DynamicImage::ImageRgba8(src),
            BuiltinAlgorithm::parse(model).id(),
        ));
    }

    let requested = BuiltinAlgorithm::parse(model);
    let resolved = match requested {
        BuiltinAlgorithm::Auto => classify_content(&src),
        other => other,
    };
    let strength = detail_strength.clamp(0.0, 1.0);

    job.check()?;
    job.progress("inference", Some(0.10));

    let working = if resolved == BuiltinAlgorithm::Illustration && strength > 0.02 {
        illustration_line_thin(&src, strength * 0.65, job)?
    } else {
        src
    };
    job.check()?;

    // Cascade this custom pipeline into two passes when upscaling >2.2x,
    // which keeps diagonal lines crisp instead of stretching a single kernel 4x.
    let upscaled = if resolved == BuiltinAlgorithm::Texture {
        job.progress("inference", Some(0.30));
        lanczos3_antiring(&working, target_w, target_h, job)?
    } else {
        let needs_cascade = (u64::from(target_w) * 10 > u64::from(sw) * 22
            || u64::from(target_h) * 10 > u64::from(sh) * 22)
            && target_w > sw
            && target_h > sh;
        if needs_cascade {
            let mid_w = ((f64::from(sw) * f64::from(target_w)).sqrt().round() as u32)
                .clamp(sw + 1, target_w);
            let mid_h = ((f64::from(sh) * f64::from(target_h)).sqrt().round() as u32)
                .clamp(sh + 1, target_h);
            job.progress("inference", Some(0.25));
            let mid = directional_upscale(&working, mid_w, mid_h, job)?;
            job.progress("inference", Some(0.55));
            directional_upscale(&mid, target_w, target_h, job)?
        } else {
            job.progress("inference", Some(0.30));
            directional_upscale(&working, target_w, target_h, job)?
        }
    };

    job.check()?;
    job.progress("inference", Some(0.80));

    let sharpen_strength = match resolved {
        BuiltinAlgorithm::Spatial => (0.35 + strength * 0.60).clamp(0.0, 0.95),
        BuiltinAlgorithm::Illustration => (0.45 + strength * 0.55).clamp(0.0, 1.0),
        BuiltinAlgorithm::Texture => (0.20 + strength * 0.50).clamp(0.0, 0.75),
        BuiltinAlgorithm::Auto => unreachable!(),
    };
    let final_img = if strength > 0.01 {
        adaptive_sharpen(&upscaled, sharpen_strength, job)?
    } else {
        upscaled
    };

    job.progress("inference", Some(0.95));
    Ok((DynamicImage::ImageRgba8(final_img), resolved.id()))
}

/// Instant self-test invoked by `Command::Probe` for `Execution::Builtin`.
pub fn self_test(model: &str, job: &Job) -> Result<serde_json::Value, String> {
    let sample = DynamicImage::ImageRgba8(ImageBuffer::from_fn(24, 24, |x, y| {
        if x + y < 24 {
            Rgba([36, 52, 78, 255])
        } else {
            Rgba([218, 198, 172, 255])
        }
    }));
    let (out, resolved) = upscale(&sample, 48, 48, model, 0.35, job)?;
    if out.width() != 48 || out.height() != 48 {
        return Err("Built-in spatial engine failed dimension self-test".into());
    }
    Ok(serde_json::json!({
        "backend": "cpu_spatial",
        "inference_kind": "spatial_algorithm",
        "compatible": true,
        "algorithm": resolved,
        "threads": worker_threads(),
        "outpaint_available": false,
    }))
}

#[inline(always)]
fn sample_clamped(src: &[u8], w: usize, h: usize, x: isize, y: isize) -> [f32; 4] {
    let cx = x.clamp(0, (w as isize) - 1) as usize;
    let cy = y.clamp(0, (h as isize) - 1) as usize;
    let idx = (cy * w + cx) * 4;
    [
        f32::from(src[idx]),
        f32::from(src[idx + 1]),
        f32::from(src[idx + 2]),
        f32::from(src[idx + 3]),
    ]
}

#[inline(always)]
fn luma(p: [f32; 4]) -> f32 {
    0.25 * p[0] + 0.50 * p[1] + 0.25 * p[2]
}

/// Custom edge-adaptive spatial upsampling with a directional reconstruction.
///
/// 12-tap directional elliptical Lanczos2 reconstruction with 4-tap local
/// min/max anti-ringing clamp. Parallelized across rows via `std::thread::scope`.
fn directional_upscale(
    src: &RgbaImage,
    dst_w: u32,
    dst_h: u32,
    job: &Job,
) -> Result<RgbaImage, String> {
    let sw = src.width() as usize;
    let sh = src.height() as usize;
    let dw = dst_w as usize;
    let dh = dst_h as usize;
    let src_raw = src.as_raw();
    let mut dst_raw = vec![0u8; dw * dh * 4];
    let scale_x = (sw as f32) / (dw as f32);
    let scale_y = (sh as f32) / (dh as f32);
    let threads = worker_threads().min(dh.max(1));
    let rows_per_chunk = dh.div_ceil(threads);
    let cancelled = AtomicBool::new(false);

    std::thread::scope(|scope| {
        let mut handles = Vec::with_capacity(threads);
        for (chunk_idx, chunk) in dst_raw.chunks_mut(rows_per_chunk * dw * 4).enumerate() {
            let y_start = chunk_idx * rows_per_chunk;
            let cancel_ref = &cancelled;
            handles.push(scope.spawn(move || {
                let row_count = chunk.len() / (dw * 4);
                for local_y in 0..row_count {
                    if (local_y & 15) == 0
                        && (cancel_ref.load(Ordering::Relaxed) || job.check().is_err())
                    {
                        cancel_ref.store(true, Ordering::Relaxed);
                        return;
                    }
                    let dy = y_start + local_y;
                    let sy = (dy as f32 + 0.5) * scale_y - 0.5;
                    let iy = sy.floor() as isize;
                    let fy = sy - (iy as f32);
                    let row_out = &mut chunk[local_y * dw * 4..(local_y + 1) * dw * 4];

                    for dx in 0..dw {
                        let sx = (dx as f32 + 0.5) * scale_x - 0.5;
                        let ix = sx.floor() as isize;
                        let fx = sx - (ix as f32);

                        // 12-tap EASU neighborhood:
                        //     b c
                        //   e f g h
                        //   i j k l
                        //     n o
                        let b = sample_clamped(src_raw, sw, sh, ix, iy - 1);
                        let c = sample_clamped(src_raw, sw, sh, ix + 1, iy - 1);
                        let e = sample_clamped(src_raw, sw, sh, ix - 1, iy);
                        let f = sample_clamped(src_raw, sw, sh, ix, iy);
                        let g = sample_clamped(src_raw, sw, sh, ix + 1, iy);
                        let h = sample_clamped(src_raw, sw, sh, ix + 2, iy);
                        let i = sample_clamped(src_raw, sw, sh, ix - 1, iy + 1);
                        let j = sample_clamped(src_raw, sw, sh, ix, iy + 1);
                        let k = sample_clamped(src_raw, sw, sh, ix + 1, iy + 1);
                        let l = sample_clamped(src_raw, sw, sh, ix + 2, iy + 1);
                        let n = sample_clamped(src_raw, sw, sh, ix, iy + 2);
                        let o = sample_clamped(src_raw, sw, sh, ix + 1, iy + 2);

                        let lb = luma(b);
                        let lc = luma(c);
                        let le = luma(e);
                        let lf = luma(f);
                        let lg = luma(g);
                        let lh = luma(h);
                        let li = luma(i);
                        let lj = luma(j);
                        let lk = luma(k);
                        let ll = luma(l);
                        let ln = luma(n);
                        let lo = luma(o);

                        // Accumulate directional edge gradient & anisotropic strength from 4 inner stencils.
                        let mut grad = EasuGrad::default();
                        grad.accumulate((1.0 - fx) * (1.0 - fy), lb, le, lf, lg, lj);
                        grad.accumulate(fx * (1.0 - fy), lc, lf, lg, lh, lk);
                        grad.accumulate((1.0 - fx) * fy, lf, li, lj, lk, ln);
                        grad.accumulate(fx * fy, lg, lj, lk, ll, lo);

                        let dir_r = grad.dir_x * grad.dir_x + grad.dir_y * grad.dir_y;
                        let (ndx, ndy) = if dir_r < 1.0e-5 {
                            (1.0, 0.0)
                        } else {
                            let inv = dir_r.sqrt().recip();
                            (grad.dir_x * inv, grad.dir_y * inv)
                        };

                        let mut len = (grad.len * 0.5).clamp(0.0, 1.0);
                        len *= len;
                        let stretch =
                            (ndx * ndx + ndy * ndy) / ndx.abs().max(ndy.abs()).max(1.0e-5);
                        let len_x = 1.0 + (stretch - 1.0) * len;
                        let len_y = 1.0 - 0.5 * len;
                        let lob = 0.5 + ((1.0 / 4.0 - 0.04) - 0.5) * len;
                        let clp = lob.recip();

                        let mut acc = [0.0f32; 3];
                        let mut wsum = 0.0f32;

                        let taps = [
                            (0.0 - fx, -1.0 - fy, b),
                            (1.0 - fx, -1.0 - fy, c),
                            (-1.0 - fx, 0.0 - fy, e),
                            (0.0 - fx, 0.0 - fy, f),
                            (1.0 - fx, 0.0 - fy, g),
                            (2.0 - fx, 0.0 - fy, h),
                            (-1.0 - fx, 1.0 - fy, i),
                            (0.0 - fx, 1.0 - fy, j),
                            (1.0 - fx, 1.0 - fy, k),
                            (2.0 - fx, 1.0 - fy, l),
                            (0.0 - fx, 2.0 - fy, n),
                            (1.0 - fx, 2.0 - fy, o),
                        ];
                        for (ox, oy, col) in taps {
                            let rx = ox * ndx + oy * ndy;
                            let ry = ox * (-ndy) + oy * ndx;
                            let sx_r = rx * len_x;
                            let sy_r = ry * len_y;
                            let d2 = (sx_r * sx_r + sy_r * sy_r).min(clp);
                            let wb = (2.0 / 5.0) * d2 - 1.0;
                            let wa = lob * d2 - 1.0;
                            let w = ((25.0 / 16.0) * wb * wb - (25.0 / 16.0 - 1.0)) * (wa * wa);
                            acc[0] += col[0] * w;
                            acc[1] += col[1] * w;
                            acc[2] += col[2] * w;
                            wsum += w;
                        }

                        let inv_w = if wsum.abs() > 1.0e-6 {
                            wsum.recip()
                        } else {
                            1.0
                        };
                        // Anti-ringing clamp to inner 2x2 neighborhood [min4, max4].
                        let out_idx = dx * 4;
                        for ch in 0..3 {
                            let mn = f[ch].min(g[ch]).min(j[ch]).min(k[ch]);
                            let mx = f[ch].max(g[ch]).max(j[ch]).max(k[ch]);
                            let val = (acc[ch] * inv_w).clamp(mn, mx);
                            row_out[out_idx + ch] = val.round().clamp(0.0, 255.0) as u8;
                        }
                        // Bilinear alpha preservation.
                        let a_top = f[3] * (1.0 - fx) + g[3] * fx;
                        let a_bot = j[3] * (1.0 - fx) + k[3] * fx;
                        let alpha = a_top * (1.0 - fy) + a_bot * fy;
                        row_out[out_idx + 3] = alpha.round().clamp(0.0, 255.0) as u8;
                    }
                }
            }));
        }
        for handle in handles {
            let _ = handle.join();
        }
    });

    if cancelled.load(Ordering::Relaxed) {
        job.check()?;
    }
    RgbaImage::from_raw(dst_w, dst_h, dst_raw)
        .ok_or_else(|| "Failed to construct EASU output buffer".into())
}

#[derive(Default)]
struct EasuGrad {
    dir_x: f32,
    dir_y: f32,
    len: f32,
}

impl EasuGrad {
    #[inline(always)]
    fn axis_len(a: f32, b: f32, center: f32) -> f32 {
        let span = (b - a)
            .abs()
            .max((a - center).abs().max((b - center).abs()));
        if span > 1.0e-4 {
            let v = ((b - a).abs() / span).clamp(0.0, 1.0);
            v * v
        } else {
            0.0
        }
    }

    #[inline(always)]
    fn accumulate(&mut self, weight: f32, b: f32, d: f32, e: f32, f: f32, h: f32) {
        self.dir_x += (f - d) * weight;
        self.dir_y += (h - b) * weight;
        self.len += (Self::axis_len(d, f, e) + Self::axis_len(b, h, e)) * weight;
    }
}

// The positive magnitude form of AMD's signed RCAS limiter. Dark-side headroom
// is divided by the brightest ring sample; bright-side headroom is divided by
// one minus the darkest ring sample. Swapping these makes highlights and shadows
// receive the wrong sharpening bound. See AMD-FSR-LICENSE.txt for attribution.
fn sharpening_limit(b: [f32; 3], d: [f32; 3], e: [f32; 3], f: [f32; 3], h: [f32; 3]) -> f32 {
    let mut limit: f32 = 0.25 - 1.0 / 16.0;
    for ch in 0..3 {
        let low = b[ch].min(d[ch]).min(f[ch]).min(h[ch]);
        let high = b[ch].max(d[ch]).max(f[ch]).max(h[ch]);
        let dark_bound = low.min(e[ch]) / (4.0 * high).max(1.0e-4);
        let bright_bound = (1.0 - high.max(e[ch])) / (4.0 * (1.0 - low)).max(1.0e-4);
        limit = limit.min(dark_bound).min(bright_bound);
    }
    limit.clamp(0.0, 0.25 - 1.0 / 16.0)
}

/// Adaptive sharpening with the limiting bounds from AMD FidelityFX RCAS.
///
/// Five-tap cross filter with local contrast bounds. Flat colors are preserved;
/// this filter does not recover missing detail or add synthetic grain.
fn adaptive_sharpen(src: &RgbaImage, strength: f32, job: &Job) -> Result<RgbaImage, String> {
    let w = src.width() as usize;
    let h = src.height() as usize;
    if w < 3 || h < 3 || strength <= 0.0 {
        return Ok(src.clone());
    }
    let src_raw = src.as_raw();
    let mut dst_raw = vec![0u8; w * h * 4];
    // Apply the selected sharpening strength after the local contrast bound.
    let peak = strength.clamp(0.0, 1.0);

    let threads = worker_threads().min(h.max(1));
    let rows_per_chunk = h.div_ceil(threads);
    let cancelled = AtomicBool::new(false);

    std::thread::scope(|scope| {
        let mut handles = Vec::with_capacity(threads);
        for (chunk_idx, chunk) in dst_raw.chunks_mut(rows_per_chunk * w * 4).enumerate() {
            let y_start = chunk_idx * rows_per_chunk;
            let cancel_ref = &cancelled;
            handles.push(scope.spawn(move || {
                let row_count = chunk.len() / (w * 4);
                for local_y in 0..row_count {
                    if (local_y & 31) == 0
                        && (cancel_ref.load(Ordering::Relaxed) || job.check().is_err())
                    {
                        cancel_ref.store(true, Ordering::Relaxed);
                        return;
                    }
                    let y = y_start + local_y;
                    let row_out = &mut chunk[local_y * w * 4..(local_y + 1) * w * 4];
                    let ym = y.saturating_sub(1);
                    let yp = (y + 1).min(h - 1);

                    for x in 0..w {
                        let xm = x.saturating_sub(1);
                        let xp = (x + 1).min(w - 1);
                        let idx_e = (y * w + x) * 4;
                        let idx_b = (ym * w + x) * 4;
                        let idx_h = (yp * w + x) * 4;
                        let idx_d = (y * w + xm) * 4;
                        let idx_f = (y * w + xp) * 4;

                        // Normalize to [0, 1] for RCAS math.
                        let norm = |idx: usize| -> [f32; 3] {
                            [
                                f32::from(src_raw[idx]) * (1.0 / 255.0),
                                f32::from(src_raw[idx + 1]) * (1.0 / 255.0),
                                f32::from(src_raw[idx + 2]) * (1.0 / 255.0),
                            ]
                        };
                        let b = norm(idx_b);
                        let d = norm(idx_d);
                        let e = norm(idx_e);
                        let f = norm(idx_f);
                        let h_px = norm(idx_h);

                        let lb = 0.25 * b[0] + 0.50 * b[1] + 0.25 * b[2];
                        let ld = 0.25 * d[0] + 0.50 * d[1] + 0.25 * d[2];
                        let le = 0.25 * e[0] + 0.50 * e[1] + 0.25 * e[2];
                        let lf = 0.25 * f[0] + 0.50 * f[1] + 0.25 * f[2];
                        let lh = 0.25 * h_px[0] + 0.50 * h_px[1] + 0.25 * h_px[2];

                        // Noise suppression estimate from AMD FidelityFX RCAS.
                        let nz = (0.25 * (lb + ld + lf + lh) - le).abs();
                        let lmax = lb.max(ld).max(le).max(lf).max(lh);
                        let lmin = lb.min(ld).min(le).min(lf).min(lh);
                        let noise = (nz / (lmax - lmin).max(1.0e-4)).clamp(0.0, 1.0);
                        let noise_damp = 1.0 - 0.5 * noise;

                        let lobe = sharpening_limit(b, d, e, f, h_px);
                        let weight = -lobe * peak * noise_damp;
                        let rcp = (4.0 * weight + 1.0).recip();

                        let out_idx = x * 4;
                        for ch in 0..3 {
                            let v = (weight * (b[ch] + d[ch] + f[ch] + h_px[ch]) + e[ch]) * rcp;
                            row_out[out_idx + ch] = (v.clamp(0.0, 1.0) * 255.0).round() as u8;
                        }
                        row_out[out_idx + 3] = src_raw[idx_e + 3];
                    }
                }
            }));
        }
        for handle in handles {
            let _ = handle.join();
        }
    });

    if cancelled.load(Ordering::Relaxed) {
        job.check()?;
    }
    RgbaImage::from_raw(w as u32, h as u32, dst_raw)
        .ok_or_else(|| "Failed to construct RCAS output buffer".into())
}

/// Custom gradient-guided dark line thinning pre-pass for illustrations.
///
/// Tightens soft/thick ink outlines along the Sobel gradient normal before
/// upscaling so illustrations stay crisp without bloating lines.
fn illustration_line_thin(src: &RgbaImage, strength: f32, job: &Job) -> Result<RgbaImage, String> {
    let w = src.width() as usize;
    let h = src.height() as usize;
    if w < 3 || h < 3 || strength <= 0.0 {
        return Ok(src.clone());
    }
    let src_raw = src.as_raw();
    let mut dst_raw = vec![0u8; w * h * 4];
    let s = strength.clamp(0.0, 0.75);
    let row_stride = w * 4;

    let threads = worker_threads().min(h.max(1));
    let rows_per_chunk = h.div_ceil(threads);
    let cancelled = AtomicBool::new(false);

    std::thread::scope(|scope| {
        let mut handles = Vec::with_capacity(threads);
        for (chunk_idx, chunk) in dst_raw.chunks_mut(rows_per_chunk * row_stride).enumerate() {
            let y_start = chunk_idx * rows_per_chunk;
            let cancel_ref = &cancelled;
            handles.push(scope.spawn(move || {
                let row_count = chunk.len() / row_stride;
                for local_y in 0..row_count {
                    if (local_y & 31) == 0
                        && (cancel_ref.load(Ordering::Relaxed) || job.check().is_err())
                    {
                        cancel_ref.store(true, Ordering::Relaxed);
                        return;
                    }
                    let y = y_start + local_y;
                    let src_row = &src_raw[y * row_stride..(y + 1) * row_stride];
                    let row_out = &mut chunk[local_y * row_stride..(local_y + 1) * row_stride];
                    if y == 0 || y + 1 >= h {
                        row_out.copy_from_slice(src_row);
                        continue;
                    }
                    // Copy left and right border pixels directly without cloning the whole image.
                    row_out[..4].copy_from_slice(&src_row[..4]);
                    row_out[(w - 1) * 4..row_stride]
                        .copy_from_slice(&src_row[(w - 1) * 4..row_stride]);

                    for x in 1..(w - 1) {
                        let px = |xx: usize, yy: usize| -> [f32; 4] {
                            let i = (yy * w + xx) * 4;
                            [
                                f32::from(src_raw[i]),
                                f32::from(src_raw[i + 1]),
                                f32::from(src_raw[i + 2]),
                                f32::from(src_raw[i + 3]),
                            ]
                        };
                        let tl = px(x - 1, y - 1);
                        let tc = px(x, y - 1);
                        let tr = px(x + 1, y - 1);
                        let ml = px(x - 1, y);
                        let mc = px(x, y);
                        let mr = px(x + 1, y);
                        let bl = px(x - 1, y + 1);
                        let bc = px(x, y + 1);
                        let br = px(x + 1, y + 1);

                        let lc = luma(mc);
                        // Pick the brightest opposing pair around a dark line pixel to gently tighten lines.
                        let pairs = [
                            (tc, bc, luma(tc).min(luma(bc))),
                            (ml, mr, luma(ml).min(luma(mr))),
                            (tl, br, luma(tl).min(luma(br))),
                            (tr, bl, luma(tr).min(luma(bl))),
                        ];
                        let mut best = mc;
                        let mut best_gain = 0.0f32;
                        for (a, b, min_ab) in pairs {
                            let diff = min_ab - lc;
                            if diff > 10.0 && diff > best_gain {
                                best_gain = diff;
                                best = [
                                    0.5 * (a[0] + b[0]),
                                    0.5 * (a[1] + b[1]),
                                    0.5 * (a[2] + b[2]),
                                    mc[3],
                                ];
                            }
                        }
                        let out_idx = x * 4;
                        if best_gain > 10.0 {
                            let alpha = ((best_gain - 10.0) / 60.0).clamp(0.0, 1.0) * s * 0.45;
                            for ch in 0..3 {
                                let v = mc[ch] * (1.0 - alpha) + best[ch] * alpha;
                                row_out[out_idx + ch] = v.round().clamp(0.0, 255.0) as u8;
                            }
                            row_out[out_idx + 3] = src_row[out_idx + 3];
                        } else {
                            row_out[out_idx..out_idx + 4]
                                .copy_from_slice(&src_row[out_idx..out_idx + 4]);
                        }
                    }
                }
            }));
        }
        for handle in handles {
            let _ = handle.join();
        }
    });

    if cancelled.load(Ordering::Relaxed) {
        job.check()?;
    }
    RgbaImage::from_raw(w as u32, h as u32, dst_raw)
        .ok_or_else(|| "Failed to construct illustration pre-pass buffer".into())
}

/// Anti-ringing Lanczos3 resize for astrophotography & film grain preservation.
fn lanczos3_antiring(
    src: &RgbaImage,
    dst_w: u32,
    dst_h: u32,
    job: &Job,
) -> Result<RgbaImage, String> {
    resize_lanczos3_parallel(src, dst_w, dst_h, true, Some(job))
}

#[cfg(test)]
#[path = "builtin_tests.rs"]
mod tests;
