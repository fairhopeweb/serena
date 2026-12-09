//! Process memory (`TASK_VM_INFO` `phys_footprint` and `getrusage` `ru_maxrss`),
//! summary statistics, and single-line JSON reporting.

use std::fmt::Write as _;

const MIB: f64 = 1024.0 * 1024.0;

#[derive(Clone, Debug)]
pub struct BenchReport {
    pub bench: &'static str,
    pub p50_ms: f64,
    pub p95_ms: f64,
    pub p99_ms: f64,
    pub mean_ms: f64,
    pub min_ms: f64,
    pub max_ms: f64,
    pub fps: f64,
    pub dropped_frames: usize,
    pub total_frames: usize,
    pub realized_nodes: usize,
    pub rss_mib: f64,
    pub notes: String,
}

impl BenchReport {
    pub fn from_samples(
        bench: &'static str,
        samples_ms: &[f64],
        fps_override: Option<f64>,
        dropped_frames: usize,
        realized_nodes: usize,
        rss_mib: f64,
        notes: String,
    ) -> Self {
        assert!(!samples_ms.is_empty(), "benchmark {bench} recorded zero samples");
        let mut sorted = samples_ms.to_vec();
        sorted.sort_by(f64::total_cmp);
        let min_ms = sorted[0];
        let max_ms = sorted[sorted.len() - 1];
        let mean_ms = sorted.iter().sum::<f64>() / sorted.len() as f64;
        let p50_ms = percentile(&sorted, 0.50);
        let p95_ms = percentile(&sorted, 0.95);
        let p99_ms = percentile(&sorted, 0.99);
        let fps = fps_override.unwrap_or_else(|| if mean_ms > 0.0 { 1000.0 / mean_ms } else { 0.0 });
        Self {
            bench,
            p50_ms,
            p95_ms,
            p99_ms,
            mean_ms,
            min_ms,
            max_ms,
            fps,
            dropped_frames,
            total_frames: samples_ms.len(),
            realized_nodes,
            rss_mib,
            notes,
        }
    }

    pub fn to_json_line(&self) -> String {
        let mut out = String::with_capacity(256);
        let _ = write!(
            out,
            concat!(
                "{{\"framework\":\"rune\",\"bench\":\"{}\",",
                "\"p50_ms\":{:.6},\"p95_ms\":{:.6},\"p99_ms\":{:.6},",
                "\"mean_ms\":{:.6},\"min_ms\":{:.6},\"max_ms\":{:.6},",
                "\"fps\":{:.3},\"dropped_frames\":{},\"total_frames\":{},",
                "\"realized_nodes\":{},\"rss_mib\":{:.3},\"notes\":\"{}\"}}"
            ),
            json_escape(self.bench),
            self.p50_ms,
            self.p95_ms,
            self.p99_ms,
            self.mean_ms,
            self.min_ms,
            self.max_ms,
            self.fps,
            self.dropped_frames,
            self.total_frames,
            self.realized_nodes,
            self.rss_mib,
            json_escape(&self.notes),
        );
        out
    }
}

fn percentile(sorted: &[f64], p: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    if sorted.len() == 1 {
        return sorted[0];
    }
    let clamped = p.clamp(0.0, 1.0);
    let pos = clamped * (sorted.len() - 1) as f64;
    let lo = (pos.floor() as usize).min(sorted.len() - 1);
    let hi = (lo + 1).min(sorted.len() - 1);
    let weight = pos - lo as f64;
    if lo == hi || weight == 0.0 {
        sorted[lo]
    } else {
        sorted[lo] + (sorted[hi] - sorted[lo]) * weight
    }
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c.is_control() => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out
}

/// Current process physical footprint in MiB via macOS `task_info(TASK_VM_INFO)`
/// (`task_vm_info_data_t.phys_footprint`), falling back to `procwatch::usage().footprint`.
#[cfg(target_os = "macos")]
pub fn phys_footprint_mib() -> f64 {
    // Verified against macOS SDK `<mach/task_info.h>`:
    // `#pragma pack(push, 4)`, `TASK_VM_INFO = 22`, `TASK_VM_INFO_COUNT = 93` (372 bytes),
    // `offsetof(task_vm_info_data_t, phys_footprint) == 144` (u32 words 36..38).
    const TASK_VM_INFO: i32 = 22;
    const TASK_VM_INFO_COUNT: u32 = 93;
    const PHYS_FOOTPRINT_WORD_OFFSET: usize = 144 / 4;

    unsafe extern "C" {
        static mach_task_self_: u32;
        fn task_info(
            target_task: u32,
            flavor: i32,
            task_info_out: *mut i32,
            task_info_out_cnt: *mut u32,
        ) -> i32;
    }

    let mut words = [0u32; TASK_VM_INFO_COUNT as usize];
    let mut count = TASK_VM_INFO_COUNT;
    let kr = unsafe {
        task_info(
            mach_task_self_,
            TASK_VM_INFO,
            words.as_mut_ptr().cast::<i32>(),
            &raw mut count,
        )
    };
    if kr == 0 && (count as usize) >= PHYS_FOOTPRINT_WORD_OFFSET + 2 {
        let mut bytes = [0u8; 8];
        bytes[..4].copy_from_slice(&words[PHYS_FOOTPRINT_WORD_OFFSET].to_ne_bytes());
        bytes[4..].copy_from_slice(&words[PHYS_FOOTPRINT_WORD_OFFSET + 1].to_ne_bytes());
        let footprint = u64::from_ne_bytes(bytes);
        return footprint as f64 / MIB;
    }
    procwatch::usage()
        .footprint
        .unwrap_or(0) as f64
        / MIB
}

#[cfg(not(target_os = "macos"))]
pub fn phys_footprint_mib() -> f64 {
    let u = procwatch::usage();
    u.footprint.or(u.resident).unwrap_or(0) as f64 / MIB
}

/// Lifetime maximum resident set size (`ru_maxrss`) in MiB via `getrusage(RUSAGE_SELF)`.
pub fn ru_maxrss_mib() -> f64 {
    let mut usage = std::mem::MaybeUninit::<libc::rusage>::zeroed();
    let rc = unsafe { libc::getrusage(libc::RUSAGE_SELF, usage.as_mut_ptr()) };
    if rc != 0 {
        return 0.0;
    }
    let usage = unsafe { usage.assume_init() };
    #[cfg(target_os = "macos")]
    {
        usage.ru_maxrss as f64 / MIB
    }
    #[cfg(not(target_os = "macos"))]
    {
        (usage.ru_maxrss as f64 * 1024.0) / MIB
    }
}
