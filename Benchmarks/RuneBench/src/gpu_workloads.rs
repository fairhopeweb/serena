//! Native Metal GPU benchmark workloads (B4–B6) using Rune's `metal-backend`.

use std::time::{Duration, Instant};

use rune::tok::motion;
use rune::{Color, Cx, El, Env, Runtime, TextStyle, col, el, oklch, row, text};

use crate::gpu::MetalOffscreen;
use crate::metrics::{BenchReport, phys_footprint_mib, ru_maxrss_mib};

const DT_120HZ: f64 = 1.0 / 120.0;

// ---------------------------------------------------------------------------
// B4: 1,000-Spring Real Metal GPU Animation Throughput (1280x800 @ 2x)
// ---------------------------------------------------------------------------

const B4_CARDS: usize = 1_000;

struct B4State {
    keys: Vec<String>,
    phase: usize,
}

impl B4State {
    fn new() -> Self {
        Self {
            keys: (0..B4_CARDS).map(|i| format!("spring-card-{i:04}")).collect(),
            phase: 0,
        }
    }
}

fn b4_view(s: &B4State, _: &mut Cx<B4State>) -> El {
    const COLS: usize = 40;
    let bg = oklch(0.13, 0.01, 260.0);
    let flipped = s.phase % 2 == 1;

    let cards = (0..B4_CARDS).map(|i| {
        let col_idx = i % COLS;
        let row_idx = i / COLS;
        let x = 64.0 + col_idx as f32 * 28.0;
        let y = 44.0 + row_idx as f32 * 28.0;
        let dir_x = if i % 2 == 0 { 1.0 } else { -1.0 };
        let dir_y = if row_idx % 2 == 0 { 1.0 } else { -1.0 };
        let dx = if flipped { 60.0 * dir_x } else { -60.0 * dir_x };
        let dy = if flipped { 40.0 * dir_y } else { -40.0 * dir_y };
        let hue = ((i * 11 + if flipped { 95 } else { 0 }) % 360) as f32;
        el().key(s.keys[i].as_str())
            .size(32.0, 20.0)
            .absolute(x, y)
            .radius(4.0)
            .fill(oklch(0.58, 0.16, hue))
            .offset(dx, dy)
            .motion(motion::SNAPPY)
    });

    el().w_full().h_full().fill(bg).children(cards)
}

pub fn run_b4() -> BenchReport {
    const WIDTH_PT: f32 = 1280.0;
    const HEIGHT_PT: f32 = 800.0;
    const SCALE: f32 = 2.0;
    const WARMUP: usize = 20;
    const MEASURED: usize = 120;

    let mut metal = MetalOffscreen::new((WIDTH_PT * SCALE) as u32, (HEIGHT_PT * SCALE) as u32);
    let mut rt = Runtime::new(B4State::new(), b4_view, (WIDTH_PT, HEIGHT_PT), Env::new(true, SCALE));

    // Initial mount + first GPU render.
    rt.frame(0.0);
    metal.render_sync(&mut rt);

    // Retarget for warmup and warm Metal pipelines/buffers.
    rt.update(|s, _| s.phase = 1);
    rt.frame(0.0);
    for _ in 0..WARMUP {
        rt.frame(DT_120HZ);
        metal.render_sync(&mut rt);
    }

    // Retarget every 40 frames outside the per-frame timer (matching SerenaBench) so all
    // 1,000 SNAPPY springs stay actively animating across all 120 measured frames.
    let mut samples_ms = Vec::with_capacity(MEASURED);
    let mut animating_frames = 0usize;
    for frame_idx in 0..MEASURED {
        if frame_idx % 40 == 0 {
            rt.update(|s, _| s.phase = 1 - s.phase);
            rt.frame(0.0);
        }
        let t0 = Instant::now();
        let active = rt.frame(DT_120HZ);
        metal.render_sync(&mut rt);
        samples_ms.push(t0.elapsed().as_secs_f64() * 1e3);
        assert!(active, "expected all 1,000 SNAPPY springs active on frame {frame_idx}");
        animating_frames += 1;
    }

    let rss_mib = phys_footprint_mib();
    let maxrss = ru_maxrss_mib();
    let notes = format!(
        "gpu={},instances={},animating_frames={animating_frames}/{MEASURED},ru_maxrss_mib={maxrss:.2}",
        metal.backend_desc,
        rt.instances.len(),
    );
    BenchReport::from_samples("b4", &samples_ms, None, 0, B4_CARDS, rss_mib, notes)
}

// ---------------------------------------------------------------------------
// B5: Multi-Threaded Stall Resilience (120 Hz Metal Under 25 ms App Stalls)
// ---------------------------------------------------------------------------

const B5_CARDS: usize = 250;

struct B5State {
    keys: Vec<String>,
    phase: usize,
    checksum: u64,
}

impl B5State {
    fn new() -> Self {
        Self {
            keys: (0..B5_CARDS).map(|i| format!("stall-card-{i:03}")).collect(),
            phase: 0,
            checksum: 0,
        }
    }
}

fn b5_view(s: &B5State, _: &mut Cx<B5State>) -> El {
    const COLS: usize = 25;
    let bg = oklch(0.13, 0.01, 260.0);
    let flipped = s.phase % 2 == 1;

    let cards = (0..B5_CARDS).map(|i| {
        let c = i % COLS;
        let r = i / COLS;
        let x = 20.0 + c as f32 * 48.0;
        let y = 16.0 + r as f32 * 72.0;
        let dir_x = if i % 2 == 0 { 1.0 } else { -1.0 };
        let dir_y = if r % 2 == 0 { 1.0 } else { -1.0 };
        let dx = if flipped { 16.0 * dir_x } else { -16.0 * dir_x };
        let dy = if flipped { 12.0 * dir_y } else { -12.0 * dir_y };
        let hue = ((i * 19 + s.phase * 45) % 360) as f32;
        el().key(s.keys[i].as_str())
            .size(44.0, 64.0)
            .absolute(x, y)
            .radius(6.0)
            .fill(oklch(0.56, 0.16, hue))
            .offset(dx, dy)
            .motion(motion::SMOOTH)
    });

    el().w_full().h_full().fill(bg).children(cards)
}

/// Deterministic FNV-1a hashing busy-loop burning real CPU cycles for `duration`.
fn burn_cpu_fnv1a(duration: Duration, seed: u64) -> u64 {
    let start = Instant::now();
    let mut h: u64 = 0xcbf2_9ce4_8422_2325 ^ seed;
    let mut x: u64 = seed.wrapping_add(1);
    while start.elapsed() < duration {
        for _ in 0..4096 {
            h ^= x & 0xff;
            h = h.wrapping_mul(0x0000_0100_0000_01b3);
            x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        }
    }
    std::hint::black_box(h)
}

/// Hybrid sleep + spin wait for crisp 120 Hz pacing on macOS without kernel timer-coalescing
/// overshoot (macOS `nanosleep` can coalesce wakeups by 2-4 ms).
fn wait_until(deadline: Instant) {
    loop {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        let rem = deadline - now;
        if rem > Duration::from_millis(5) {
            std::thread::sleep(rem - Duration::from_millis(4));
        } else if rem > Duration::from_micros(250) {
            std::thread::yield_now();
        } else {
            std::hint::spin_loop();
        }
    }
}

pub fn run_b5() -> BenchReport {
    const WIDTH_PT: f32 = 1280.0;
    const HEIGHT_PT: f32 = 800.0;
    const SCALE: f32 = 2.0;
    let period = Duration::from_secs_f64(DT_120HZ);
    let stall_duration = Duration::from_millis(25);
    let bench_duration = Duration::from_secs(1);

    let mut metal = MetalOffscreen::new((WIDTH_PT * SCALE) as u32, (HEIGHT_PT * SCALE) as u32);
    let mut rt = Runtime::new(B5State::new(), b5_view, (WIDTH_PT, HEIGHT_PT), Env::new(true, SCALE));

    // Warmup initial frame + 10 frames so pipeline compilation never distorts the 1.0 s window.
    rt.frame(0.0);
    metal.render_sync(&mut rt);
    rt.update(|s, _| s.phase = 1);
    for _ in 0..10 {
        rt.frame(DT_120HZ);
        metal.render_sync(&mut rt);
    }

    let bench_start = Instant::now();
    let mut last_present = bench_start;
    let mut next_deadline = bench_start + period;
    let mut intervals_ms = Vec::with_capacity(140);
    let mut app_stalls = 0usize;
    let mut frame_idx = 0usize;

    while bench_start.elapsed() < bench_duration {
        wait_until(next_deadline);
        if bench_start.elapsed() >= bench_duration {
            break;
        }

        frame_idx += 1;
        if frame_idx % 6 == 0 {
            app_stalls += 1;
            let seed = frame_idx as u64;
            rt.update(|s, _| {
                // Single-threaded UI loop (../rune/ARCHITECTURE.md): app CPU work blocks the
                // same thread that drives Runtime::frame and GPU submission.
                s.checksum ^= burn_cpu_fnv1a(stall_duration, seed);
                s.phase += 1;
            });
        }

        let step_dt = last_present.elapsed().as_secs_f64().clamp(0.001, 0.1);
        rt.frame(step_dt);
        metal.render_sync(&mut rt);

        let present_now = Instant::now();
        let dt_ms = (present_now - last_present).as_secs_f64() * 1e3;
        intervals_ms.push(dt_ms);
        last_present = present_now;

        next_deadline = if present_now >= next_deadline + period {
            present_now + period
        } else {
            next_deadline + period
        };
    }

    let total_elapsed_s = (last_present - bench_start).as_secs_f64().max(1e-6);
    let fps = intervals_ms.len() as f64 / total_elapsed_s;
    let dropped_frames = intervals_ms.iter().filter(|&&dt| dt > 12.0).count();
    let rss_mib = phys_footprint_mib();
    let maxrss = ru_maxrss_mib();
    std::hint::black_box(rt.state.checksum);

    BenchReport::from_samples(
        "b5",
        &intervals_ms,
        Some(fps),
        dropped_frames,
        B5_CARDS,
        rss_mib,
        format!("app_stalls={app_stalls},single_threaded_ui,ru_maxrss_mib={maxrss:.2}"),
    )
}

// ---------------------------------------------------------------------------
// B6: Cold First Frame + Resident Memory (64-card styled dashboard @ 1280x800x2)
// ---------------------------------------------------------------------------

struct B6State {
    titles: Vec<String>,
    values: Vec<String>,
}

impl B6State {
    fn new() -> Self {
        Self {
            titles: (0..64).map(|i| format!("Service {:02}", i + 1)).collect(),
            values: (0..64).map(|i| format!("{:.1} ms", 1.2 + (i % 17) as f32 * 0.4)).collect(),
        }
    }
}

fn b6_view(s: &B6State, _: &mut Cx<B6State>) -> El {
    let bg = oklch(0.14, 0.01, 260.0);
    let card_bg = oklch(0.20, 0.012, 260.0);
    let border = oklch(0.30, 0.012, 260.0);
    let muted = oklch(0.72, 0.01, 260.0);

    let header = row()
        .w_full()
        .h(44.0)
        .px(16.0)
        .gap(10.0)
        .items_center()
        .fill(card_bg)
        .border(1.0, border)
        .child(
            text("Telemetry Dashboard")
                .font(TextStyle::new(15.0, 600.0))
                .color(Color::WHITE)
                .grow(1.0),
        )
        .child(
            text("64 nodes • Metal 2x")
                .font(TextStyle::new(12.0, 400.0))
                .color(muted),
        );

    let grid_rows = (0..8).map(|r| {
        row().w_full().grow(1.0).gap(8.0).children((0..8).map(|c| {
            let idx = r * 8 + c;
            let hue = ((idx * 17) % 360) as f32;
            col()
                .key(format!("dash-card-{idx:02}"))
                .grow(1.0)
                .h_full()
                .padding(10.0)
                .gap(4.0)
                .radius(8.0)
                .fill(card_bg)
                .border(1.0, border)
                .child(
                    row()
                        .w_full()
                        .gap(6.0)
                        .items_center()
                        .child(el().size(8.0, 8.0).radius(4.0).fill(oklch(0.68, 0.16, hue)))
                        .child(
                            text(&s.titles[idx])
                                .font(TextStyle::new(11.0, 600.0))
                                .color(Color::WHITE),
                        ),
                )
                .child(
                    text(&s.values[idx])
                        .font(TextStyle::new(14.0, 500.0))
                        .color(oklch(0.84, 0.06, hue)),
                )
        }))
    });

    col()
        .w_full()
        .h_full()
        .fill(bg)
        .child(header)
        .child(col().w_full().grow(1.0).padding(12.0).gap(8.0).children(grid_rows))
}

pub fn run_b6(process_t0: Instant) -> BenchReport {
    const WIDTH_PT: f32 = 1280.0;
    const HEIGHT_PT: f32 = 800.0;
    const SCALE: f32 = 2.0;

    let mut metal = MetalOffscreen::new((WIDTH_PT * SCALE) as u32, (HEIGHT_PT * SCALE) as u32);
    let mut rt = Runtime::new(B6State::new(), b6_view, (WIDTH_PT, HEIGHT_PT), Env::new(true, SCALE));
    rt.frame(0.0);
    metal.render_sync(&mut rt);
    let elapsed_ms = process_t0.elapsed().as_secs_f64() * 1e3;

    let realized_nodes = rt.elements().len();
    let rss_mib = phys_footprint_mib();
    let maxrss = ru_maxrss_mib();
    let notes = format!(
        "cards=64,gpu={},instances={},ru_maxrss_mib={maxrss:.2}",
        metal.backend_desc,
        rt.instances.len(),
    );
    // Keep GPU + Runtime live until after footprint sampling.
    std::hint::black_box((&metal.target, &rt.instances));
    BenchReport::from_samples("b6", &[elapsed_ms], None, 0, realized_nodes, rss_mib, notes)
}
