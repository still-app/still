//! Multi-threaded separable Lanczos3 resampler with optional single-pass
//! separable anti-ringing (mpv/libplacebo style).
//!
//! - Precomputes flat contiguous 1D normalized Lanczos3 tap tables once per
//!   axis, with proper downscale kernel widening `3.0 * (1.0 / scale).max(1.0)`.
//! - Uses 12-bit (`u16` scaled by 16) intermediate storage between horizontal
//!   and vertical passes (50% memory bandwidth vs `f32`, zero 8-bit banding).
//! - Parallelizes both passes with `std::thread::scope` and periodic job
//!   cancellation checks, using a reusable per-worker row accumulator in the
//!   vertical pass so LLVM auto-vectorizes the inner FMA loop cleanly.

use super::jobs::Job;
use image::RgbaImage;
use std::sync::atomic::{AtomicBool, Ordering};

const INTER_SCALE: f32 = 16.0;
const INTER_MAX: f32 = 255.0 * INTER_SCALE;
const INV_INTER_SCALE: f32 = 1.0 / INTER_SCALE;
/// Below this pixel workload, thread spawn overhead outweighs parallel gains.
const PARALLEL_PIXEL_THRESHOLD: usize = 16_384;

pub(crate) fn worker_threads() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get().clamp(1, 16))
        .unwrap_or(4)
}

#[derive(Clone, Copy)]
struct TapSpan {
    start: usize,
    len: usize,
    offset: usize,
    brack_lo: usize,
    brack_hi: usize,
}

struct AxisTable {
    spans: Vec<TapSpan>,
    weights: Vec<f32>,
}

#[inline]
fn lanczos3(x: f64) -> f64 {
    let ax = x.abs();
    if ax < 1e-12 {
        1.0
    } else if ax >= 3.0 {
        0.0
    } else {
        let pi_x = std::f64::consts::PI * ax;
        let pi_x3 = pi_x / 3.0;
        (pi_x.sin() / pi_x) * (pi_x3.sin() / pi_x3)
    }
}

fn build_lanczos3_table(src_len: usize, dst_len: usize) -> AxisTable {
    let scale = (dst_len as f64) / (src_len as f64);
    let filter_scale = scale.min(1.0);
    let support = 3.0 * (1.0 / scale).max(1.0);
    let max_idx = (src_len - 1) as isize;
    let est_taps = (2.0 * support).ceil() as usize + 2;

    let mut spans = Vec::with_capacity(dst_len);
    let mut weights = Vec::with_capacity(dst_len.saturating_mul(est_taps));

    for dst_i in 0..dst_len {
        let center = (dst_i as f64 + 0.5) / scale - 0.5;
        let base = center.floor() as isize;
        let brack_lo = base.clamp(0, max_idx) as usize;
        let brack_hi = (base + 1).clamp(0, max_idx) as usize;

        let left = (center - support).ceil().max(0.0) as usize;
        let right = (center + support).floor().min((src_len - 1) as f64) as usize;

        let offset = weights.len();
        if left > right {
            let nearest = center.round().clamp(0.0, (src_len - 1) as f64) as usize;
            weights.push(1.0);
            spans.push(TapSpan {
                start: nearest,
                len: 1,
                offset,
                brack_lo,
                brack_hi,
            });
            continue;
        }

        let mut sum = 0.0f64;
        for k in left..=right {
            let w = lanczos3((k as f64 - center) * filter_scale);
            weights.push(w as f32);
            sum += w;
        }

        let slice = &mut weights[offset..];
        if sum.abs() > 1e-12 {
            let inv = (1.0 / sum) as f32;
            for w in slice.iter_mut() {
                *w *= inv;
            }
            let mut trim_start = 0;
            while trim_start + 1 < slice.len() && slice[trim_start] == 0.0 {
                trim_start += 1;
            }
            let mut trim_end = slice.len();
            while trim_end > trim_start + 1 && slice[trim_end - 1] == 0.0 {
                trim_end -= 1;
            }
            if trim_start > 0 {
                slice.copy_within(trim_start..trim_end, 0);
            }
            let kept = trim_end - trim_start;
            weights.truncate(offset + kept);
            spans.push(TapSpan {
                start: left + trim_start,
                len: kept,
                offset,
                brack_lo,
                brack_hi,
            });
        } else {
            let nearest = center.round().clamp(0.0, (src_len - 1) as f64) as usize;
            weights.truncate(offset);
            weights.push(1.0);
            spans.push(TapSpan {
                start: nearest,
                len: 1,
                offset,
                brack_lo,
                brack_hi,
            });
        }
    }

    AxisTable { spans, weights }
}

trait InterSample: Copy + Sync {
    fn to_f32(self) -> f32;
    fn min_val(self, other: Self) -> Self;
    fn max_val(self, other: Self) -> Self;
}

impl InterSample for u8 {
    #[inline(always)]
    fn to_f32(self) -> f32 {
        f32::from(self)
    }
    #[inline(always)]
    fn min_val(self, other: Self) -> Self {
        self.min(other)
    }
    #[inline(always)]
    fn max_val(self, other: Self) -> Self {
        self.max(other)
    }
}

impl InterSample for u16 {
    #[inline(always)]
    fn to_f32(self) -> f32 {
        f32::from(self)
    }
    #[inline(always)]
    fn min_val(self, other: Self) -> Self {
        self.min(other)
    }
    #[inline(always)]
    fn max_val(self, other: Self) -> Self {
        self.max(other)
    }
}

trait HorizDest: Copy + Send + Sync + Default {
    fn pack(val: f32) -> Self;
}

impl HorizDest for u8 {
    #[inline(always)]
    fn pack(val: f32) -> Self {
        val.round().clamp(0.0, 255.0) as u8
    }
}

impl HorizDest for u16 {
    #[inline(always)]
    fn pack(val: f32) -> Self {
        (val * INTER_SCALE).round().clamp(0.0, INTER_MAX) as u16
    }
}

fn check_cancelled(job: Option<&Job>, cancelled: &AtomicBool) -> bool {
    if cancelled.load(Ordering::Relaxed) {
        return true;
    }
    if let Some(job) = job
        && job.check().is_err()
    {
        cancelled.store(true, Ordering::Relaxed);
        return true;
    }
    false
}

fn horizontal_pass<D: HorizDest>(
    src: &[u8],
    sw: usize,
    sh: usize,
    dw: usize,
    table: &AxisTable,
    antiring: bool,
    job: Option<&Job>,
) -> Result<Vec<D>, String> {
    let out_len = dw
        .checked_mul(sh)
        .and_then(|n| n.checked_mul(4))
        .ok_or("Horizontal resize buffer size overflow")?;
    let mut dst = vec![D::default(); out_len];
    let src_stride = sw * 4;
    let dst_stride = dw * 4;

    let work_pixels = dw.saturating_mul(sh);
    let threads = if work_pixels < PARALLEL_PIXEL_THRESHOLD {
        1
    } else {
        worker_threads().min(sh.max(1))
    };
    let rows_per_chunk = sh.div_ceil(threads);
    let cancelled = AtomicBool::new(false);

    let process_chunk = |y_start: usize, chunk: &mut [D]| {
        let row_count = chunk.len() / dst_stride;
        for local_y in 0..row_count {
            if (local_y & 15) == 0 && check_cancelled(job, &cancelled) {
                return;
            }
            let y = y_start + local_y;
            let src_row = &src[y * src_stride..(y + 1) * src_stride];
            let dst_row = &mut chunk[local_y * dst_stride..(local_y + 1) * dst_stride];

            for (dx, span) in table.spans.iter().enumerate() {
                let mut r = 0.0f32;
                let mut g = 0.0f32;
                let mut b = 0.0f32;
                let mut a = 0.0f32;
                let tap_weights = &table.weights[span.offset..span.offset + span.len];
                let mut p = span.start * 4;
                for &w in tap_weights {
                    r += f32::from(src_row[p]) * w;
                    g += f32::from(src_row[p + 1]) * w;
                    b += f32::from(src_row[p + 2]) * w;
                    a += f32::from(src_row[p + 3]) * w;
                    p += 4;
                }
                if antiring {
                    let p0 = span.brack_lo * 4;
                    let p1 = span.brack_hi * 4;
                    r = r.clamp(
                        f32::from(src_row[p0].min(src_row[p1])),
                        f32::from(src_row[p0].max(src_row[p1])),
                    );
                    g = g.clamp(
                        f32::from(src_row[p0 + 1].min(src_row[p1 + 1])),
                        f32::from(src_row[p0 + 1].max(src_row[p1 + 1])),
                    );
                    b = b.clamp(
                        f32::from(src_row[p0 + 2].min(src_row[p1 + 2])),
                        f32::from(src_row[p0 + 2].max(src_row[p1 + 2])),
                    );
                    a = a.clamp(
                        f32::from(src_row[p0 + 3].min(src_row[p1 + 3])),
                        f32::from(src_row[p0 + 3].max(src_row[p1 + 3])),
                    );
                }
                let out = dx * 4;
                dst_row[out] = D::pack(r);
                dst_row[out + 1] = D::pack(g);
                dst_row[out + 2] = D::pack(b);
                dst_row[out + 3] = D::pack(a);
            }
        }
    };

    if threads <= 1 {
        process_chunk(0, &mut dst);
    } else {
        std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(threads);
            for (chunk_idx, chunk) in dst.chunks_mut(rows_per_chunk * dst_stride).enumerate() {
                let y_start = chunk_idx * rows_per_chunk;
                handles.push(scope.spawn(move || process_chunk(y_start, chunk)));
            }
            for handle in handles {
                let _ = handle.join();
            }
        });
    }

    if cancelled.load(Ordering::Relaxed)
        && let Some(job) = job
    {
        job.check()?;
    }
    Ok(dst)
}

fn vertical_pass<S: InterSample>(
    src: &[S],
    dw: usize,
    dh: usize,
    table: &AxisTable,
    inv_scale: f32,
    antiring: bool,
    job: Option<&Job>,
) -> Result<Vec<u8>, String> {
    let out_len = dw
        .checked_mul(dh)
        .and_then(|n| n.checked_mul(4))
        .ok_or("Vertical resize buffer size overflow")?;
    let mut dst = vec![0u8; out_len];
    let row_stride = dw * 4;

    let work_pixels = dw.saturating_mul(dh);
    let threads = if work_pixels < PARALLEL_PIXEL_THRESHOLD {
        1
    } else {
        worker_threads().min(dh.max(1))
    };
    let rows_per_chunk = dh.div_ceil(threads);
    let cancelled = AtomicBool::new(false);

    let process_chunk = |y_start: usize, chunk: &mut [u8]| {
        let row_count = chunk.len() / row_stride;
        let mut row_buf = vec![0.0f32; row_stride];
        for local_y in 0..row_count {
            if (local_y & 15) == 0 && check_cancelled(job, &cancelled) {
                return;
            }
            let dy = y_start + local_y;
            let span = table.spans[dy];
            let tap_weights = &table.weights[span.offset..span.offset + span.len];

            row_buf.fill(0.0);
            for (k, &w) in tap_weights.iter().enumerate() {
                let sy = span.start + k;
                let src_row = &src[sy * row_stride..(sy + 1) * row_stride];
                for (acc, &px) in row_buf.iter_mut().zip(src_row.iter()) {
                    *acc += px.to_f32() * w;
                }
            }

            let out_row = &mut chunk[local_y * row_stride..(local_y + 1) * row_stride];
            if antiring {
                let lo_row = &src[span.brack_lo * row_stride..(span.brack_lo + 1) * row_stride];
                let hi_row = &src[span.brack_hi * row_stride..(span.brack_hi + 1) * row_stride];
                for (((out, &acc), &a), &b) in out_row
                    .iter_mut()
                    .zip(row_buf.iter())
                    .zip(lo_row.iter())
                    .zip(hi_row.iter())
                {
                    let mn = a.min_val(b).to_f32();
                    let mx = a.max_val(b).to_f32();
                    *out = (acc.clamp(mn, mx) * inv_scale).round().clamp(0.0, 255.0) as u8;
                }
            } else {
                for (out, &acc) in out_row.iter_mut().zip(row_buf.iter()) {
                    *out = (acc * inv_scale).round().clamp(0.0, 255.0) as u8;
                }
            }
        }
    };

    if threads <= 1 {
        process_chunk(0, &mut dst);
    } else {
        std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(threads);
            for (chunk_idx, chunk) in dst.chunks_mut(rows_per_chunk * row_stride).enumerate() {
                let y_start = chunk_idx * rows_per_chunk;
                handles.push(scope.spawn(move || process_chunk(y_start, chunk)));
            }
            for handle in handles {
                let _ = handle.join();
            }
        });
    }

    if cancelled.load(Ordering::Relaxed)
        && let Some(job) = job
    {
        job.check()?;
    }
    Ok(dst)
}

/// Resize `src` to exact `(dst_w, dst_h)` using parallel separable Lanczos3.
///
/// When `antiring` is `true`, each axis clamps the reconstructed sample to the
/// `[min, max]` of its 2 nearest bracketing source samples in the same pass,
/// eliminating ringing halos without a second resize or extra full-size buffer.
pub(crate) fn resize_lanczos3_parallel(
    src: &RgbaImage,
    dst_w: u32,
    dst_h: u32,
    antiring: bool,
    job: Option<&Job>,
) -> Result<RgbaImage, String> {
    let (sw, sh) = src.dimensions();
    if sw == 0 || sh == 0 || dst_w == 0 || dst_h == 0 {
        return Err("Resize dimensions must be positive".into());
    }
    if let Some(job) = job {
        job.check()?;
    }
    if sw == dst_w && sh == dst_h {
        return Ok(src.clone());
    }

    let sw_u = sw as usize;
    let sh_u = sh as usize;
    let dw_u = dst_w as usize;
    let dh_u = dst_h as usize;

    let dst_raw = if sw_u == dw_u {
        let v_table = build_lanczos3_table(sh_u, dh_u);
        vertical_pass(src.as_raw(), dw_u, dh_u, &v_table, 1.0, antiring, job)?
    } else if sh_u == dh_u {
        let h_table = build_lanczos3_table(sw_u, dw_u);
        horizontal_pass::<u8>(src.as_raw(), sw_u, sh_u, dw_u, &h_table, antiring, job)?
    } else {
        let h_table = build_lanczos3_table(sw_u, dw_u);
        let inter =
            horizontal_pass::<u16>(src.as_raw(), sw_u, sh_u, dw_u, &h_table, antiring, job)?;
        if let Some(job) = job {
            job.check()?;
        }
        let v_table = build_lanczos3_table(sh_u, dh_u);
        vertical_pass(&inter, dw_u, dh_u, &v_table, INV_INTER_SCALE, antiring, job)?
    };

    RgbaImage::from_raw(dst_w, dst_h, dst_raw)
        .ok_or_else(|| "Failed to construct Lanczos3 output buffer".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{ImageBuffer, Rgba};
    use std::path::PathBuf;

    #[test]
    fn lanczos3_hits_exact_dimensions_for_upscale_downscale_and_single_axis() {
        let src = ImageBuffer::from_fn(64, 48, |x, y| {
            Rgba([(x * 4) as u8, (y * 5) as u8, ((x + y) * 2) as u8, 255])
        });
        for (dw, dh) in [(192, 144), (31, 19), (64, 120), (120, 48), (64, 48), (1, 1)] {
            for antiring in [false, true] {
                let out = resize_lanczos3_parallel(&src, dw, dh, antiring, None).unwrap();
                assert_eq!(out.dimensions(), (dw, dh));
            }
        }
    }

    #[test]
    fn lanczos3_preserves_flat_color_identically() {
        let flat = ImageBuffer::from_pixel(53, 41, Rgba([73, 149, 211, 200]));
        for (dw, dh) in [(160, 120), (20, 15)] {
            for antiring in [false, true] {
                let out = resize_lanczos3_parallel(&flat, dw, dh, antiring, None).unwrap();
                assert!(out.pixels().all(|p| p.0 == [73, 149, 211, 200]));
            }
        }
    }

    #[test]
    fn antiring_clamps_step_edge_within_local_source_bounds() {
        // High-contrast step edge (40 -> 215) triggers classic Lanczos3 ringing
        // overshoot/undershoot without anti-ringing.
        let src = ImageBuffer::from_fn(40, 40, |x, y| {
            if x < 20 && y < 20 {
                Rgba([40, 40, 40, 255])
            } else {
                Rgba([215, 215, 215, 255])
            }
        });

        let ringed = resize_lanczos3_parallel(&src, 160, 160, false, None).unwrap();
        let clean = resize_lanczos3_parallel(&src, 160, 160, true, None).unwrap();

        let min_ringed = ringed.pixels().map(|p| p[0]).min().unwrap();
        let max_ringed = ringed.pixels().map(|p| p[0]).max().unwrap();
        assert!(
            min_ringed < 40 || max_ringed > 215,
            "Plain Lanczos3 should exhibit expected Gibbs ringing on a hard step edge"
        );

        let min_clean = clean.pixels().map(|p| p[0]).min().unwrap();
        let max_clean = clean.pixels().map(|p| p[0]).max().unwrap();
        assert!(
            min_clean >= 40 && max_clean <= 215,
            "Anti-ringing output [{min_clean}, {max_clean}] must stay strictly inside [40, 215]"
        );
    }

    #[test]
    fn downscale_preserves_average_energy_without_aliasing_collapse() {
        // 4x4 checkerboard downscaled 2x should average cleanly toward mid-gray.
        let src = ImageBuffer::from_fn(128, 128, |x, y| {
            let v = if ((x / 2) + (y / 2)) % 2 == 0 {
                40
            } else {
                200
            };
            Rgba([v, v, v, 255])
        });
        let down = resize_lanczos3_parallel(&src, 32, 32, false, None).unwrap();
        let avg: f64 = down.pixels().map(|p| f64::from(p[0])).sum::<f64>() / (32.0 * 32.0);
        assert!(
            (avg - 120.0).abs() < 6.0,
            "Expected downscale average near 120, got {avg}"
        );
    }

    #[test]
    fn resize_respects_job_cancellation() {
        let src = ImageBuffer::from_pixel(160, 120, Rgba([10, 20, 30, 255]));
        let job = Job::for_test(PathBuf::from("cancel-resample"));
        job.cancel();
        let err = resize_lanczos3_parallel(&src, 320, 240, true, Some(&job)).unwrap_err();
        assert!(err.contains("cancelled"));
    }
}
