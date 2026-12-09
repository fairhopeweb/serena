//! CPU/layout/virtualization benchmark workloads (B1–B3) using idiomatic Rune APIs.

use std::borrow::Cow;
use std::time::Instant;

use rune::{
    Color, Cx, El, Env, GrowthSpec, Runtime, ScrollSpec, TextStyle, col, el, memo, oklch,
    region_with, row, text,
};

use crate::metrics::{BenchReport, phys_footprint_mib, ru_maxrss_mib};

const DT_120HZ: f64 = 1.0 / 120.0;

// ---------------------------------------------------------------------------
// B1: Complex Stateful Hierarchy (1,000 & 5,000 nested stateful cards)
// ---------------------------------------------------------------------------

struct B1State {
    groups: usize,
    rows_per_group: usize,
    group_keys: Vec<String>,
    card_keys: Vec<String>,
    card_titles: Vec<String>,
    group_revs: Vec<u64>,
    card_counts: Vec<u64>,
}

impl B1State {
    fn new(groups: usize, rows_per_group: usize) -> Self {
        let total = groups * rows_per_group;
        Self {
            groups,
            rows_per_group,
            group_keys: (0..groups).map(|g| format!("group-{g:02}")).collect(),
            card_keys: (0..total).map(|i| format!("card-{i:04}")).collect(),
            card_titles: (0..total).map(|i| format!("Metric card #{i:04}")).collect(),
            group_revs: vec![0; groups],
            card_counts: vec![0; total],
        }
    }
}

fn b1_view(s: &B1State, _: &mut Cx<B1State>) -> El {
    let bg = oklch(0.14, 0.01, 260.0);
    let card_bg = oklch(0.20, 0.01, 260.0);
    let muted = oklch(0.72, 0.01, 260.0);

    let group_nodes = (0..s.groups).map(|g| {
        region_with(s.group_keys[g].as_str(), s.group_revs[g], || {
            let base = g * s.rows_per_group;
            col().w_full().gap(2.0).children((0..s.rows_per_group).map(|r| {
                let idx = base + r;
                let count = s.card_counts[idx];
                let hue = ((idx * 29) % 360) as f32;
                memo(s.card_keys[idx].as_str(), count, || {
                    row()
                        .w_full()
                        .h(32.0)
                        .px(10.0)
                        .gap(8.0)
                        .items_center()
                        .radius(6.0)
                        .fill(card_bg)
                        .child(el().size(8.0, 8.0).radius(4.0).fill(oklch(0.68, 0.15, hue)))
                        .child(
                            text(&s.card_titles[idx])
                                .font(TextStyle::new(12.0, 500.0))
                                .color(Color::WHITE)
                                .grow(1.0),
                        )
                        .child(
                            text(format!("{count}"))
                                .font(TextStyle::new(12.0, 400.0))
                                .color(muted),
                        )
                })
            }))
        })
    });

    col().w_full().h_full().fill(bg).child(
        col()
            .key("b1-scroll")
            .w_full()
            .h_full()
            .scroll(ScrollSpec { stick_bottom: false })
            .child(col().w_full().padding(8.0).gap(4.0).children(group_nodes)),
    )
}

pub fn run_b1(
    bench_id: &'static str,
    groups: usize,
    rows_per_group: usize,
    measured_frames: usize,
) -> BenchReport {
    const WARMUP: usize = 10;
    let total_cards = groups * rows_per_group;
    let mut rt = Runtime::new(
        B1State::new(groups, rows_per_group),
        b1_view,
        (1440.0, 900.0),
        Env::new(true, 2.0),
    );
    rt.frame(0.0);

    let mut samples_ms = Vec::with_capacity(measured_frames);
    for iter in 0..(WARMUP + measured_frames) {
        let g = iter % groups;
        let r = (iter / groups) % rows_per_group;
        let idx = g * rows_per_group + r;
        let commits_before = rt.stats.commits;

        let t0 = Instant::now();
        rt.state.card_counts[idx] += 1;
        rt.state.group_revs[g] += 1;
        rt.invalidate();
        rt.frame(DT_120HZ);
        let dt_ms = t0.elapsed().as_secs_f64() * 1e3;

        assert_eq!(rt.stats.commits - commits_before, 1, "expected 1 commit per b1 frame");
        if iter >= WARMUP {
            samples_ms.push(dt_ms);
        }
    }

    let realized_nodes = rt.elements().len();
    let rss_mib = phys_footprint_mib();
    let maxrss = ru_maxrss_mib();
    BenchReport::from_samples(
        bench_id,
        &samples_ms,
        None,
        0,
        realized_nodes,
        rss_mib,
        format!("cards={total_cards},ru_maxrss_mib={maxrss:.2}"),
    )
}

// ---------------------------------------------------------------------------
// B2: Streaming Chat Commit (exact streaming_commit_bench layout)
// ---------------------------------------------------------------------------

const B2_ROWS: usize = 3_000;

struct B2State {
    keys: Vec<String>,
    revision: u64,
}

fn b2_view(_s: &B2State, _: &mut Cx<B2State>) -> El {
    let sidebar = region_with("sidebar", (), || {
        col().w(220.0).h_full().children((0..40).map(|i| {
            row()
                .h(20.0)
                .child(text(format!("Conversation {i}")).font(TextStyle::new(12.0, 400.0)))
                .child(el().size(8.0, 8.0).fill(Color::WHITE))
        }))
    });
    let rows = col()
        .key("rows")
        .w_full()
        .growth(GrowthSpec::default())
        .virtual_rows(
            B2_ROWS,
            72.0,
            |s: &B2State, i| s.keys[i].as_str().into(),
            |s: &B2State, i| {
                let revision = if i == B2_ROWS - 1 { s.revision } else { 0 };
                memo(&s.keys[i], revision, || {
                    col()
                        .w_full()
                        .h(72.0)
                        .padding(6.0)
                        .gap(3.0)
                        .child(
                            row()
                                .gap(6.0)
                                .child(el().size(14.0, 14.0).fill(Color::WHITE))
                                .child(
                                    text(format!("Message {i}"))
                                        .font(TextStyle::new(12.0, 600.0)),
                                ),
                        )
                        .child(
                            text(format!(
                                "Streaming response revision {revision}: deterministic text payload"
                            ))
                            .font(TextStyle::new(13.0, 400.0)),
                        )
                        .child(el().h(2.0).w(200.0 + (revision % 50) as f32).fill(Color::WHITE))
                })
            },
        )
        .virtual_overscan(1.0, 0.5)
        .virtual_rows_version(0u64);

    row().w_full().h_full().child(sidebar).child(
        col()
            .key("scroll")
            .grow(1.0)
            .h_full()
            .scroll(ScrollSpec { stick_bottom: true })
            .child(rows),
    )
}

pub fn run_b2() -> BenchReport {
    const WARMUP: usize = 30;
    const MEASURED: usize = 240;

    let mut rt = Runtime::new(
        B2State {
            keys: (0..B2_ROWS).map(|i| format!("message-{i:04}")).collect(),
            revision: 0,
        },
        b2_view,
        (1440.0, 900.0),
        Env::new(true, 2.0),
    );
    rt.frame(0.0);

    let mut samples_ms = Vec::with_capacity(MEASURED);
    for iter in 0..(WARMUP + MEASURED) {
        let commits_before = rt.stats.commits;
        let t0 = Instant::now();
        rt.state.revision += 1;
        rt.invalidate();
        rt.frame(DT_120HZ);
        let dt_ms = t0.elapsed().as_secs_f64() * 1e3;

        assert_eq!(rt.stats.commits - commits_before, 1, "expected 1 commit per b2 frame");
        if iter >= WARMUP {
            samples_ms.push(dt_ms);
        }
    }

    let elements = rt.elements();
    let mounted = elements
        .iter()
        .filter(|e| e.key.as_deref().is_some_and(|k| k.starts_with("message-")))
        .count();
    assert!((15..=40).contains(&mounted), "unexpected mounted row count: {mounted}");
    let rss_mib = phys_footprint_mib();
    let maxrss = ru_maxrss_mib();
    BenchReport::from_samples(
        "b2",
        &samples_ms,
        None,
        0,
        mounted,
        rss_mib,
        format!("elements={},ru_maxrss_mib={maxrss:.2}", elements.len()),
    )
}

// ---------------------------------------------------------------------------
// B3: Large Variable-Height List (100,000 & 1,000,000 rows)
// ---------------------------------------------------------------------------

struct B3State {
    count: usize,
}

fn b3_view(s: &B3State, _: &mut Cx<B3State>) -> El {
    let bg = oklch(0.14, 0.01, 260.0);
    let row_even = oklch(0.18, 0.01, 260.0);
    let row_odd = oklch(0.20, 0.01, 260.0);
    let muted = oklch(0.70, 0.01, 260.0);

    let list = col()
        .key("rows")
        .w_full()
        .growth(GrowthSpec::default())
        .virtual_rows(
            s.count,
            52.0,
            |_: &B3State, i| Cow::Owned(format!("row-{i}")),
            move |_: &B3State, i| {
                let h = 32.0 + (i % 5) as f32 * 12.0;
                let fill = if i % 2 == 0 { row_even } else { row_odd };
                let hue = ((i * 37) % 360) as f32;
                memo(format!("row-{i}"), 0u64, || {
                    row()
                        .w_full()
                        .h(h)
                        .px(14.0)
                        .gap(10.0)
                        .items_center()
                        .fill(fill)
                        .child(el().size(10.0, 10.0).radius(5.0).fill(oklch(0.68, 0.14, hue)))
                        .child(
                            text(format!("Row #{i}"))
                                .font(TextStyle::new(13.0, 500.0))
                                .color(Color::WHITE)
                                .grow(1.0),
                        )
                        .child(
                            text(format!("h={h:.0}px"))
                                .font(TextStyle::new(11.0, 400.0))
                                .color(muted),
                        )
                })
            },
        )
        .virtual_row_heights(|_: &B3State, i| 32.0 + (i % 5) as f32 * 12.0)
        .virtual_row_heights_version(0u64)
        .virtual_overscan(1.0, 0.5)
        .virtual_rows_version(0u64);

    col().w_full().h_full().fill(bg).child(
        col()
            .key("scroll")
            .w_full()
            .h_full()
            .scroll(ScrollSpec { stick_bottom: false })
            .child(list),
    )
}

pub fn run_b3(bench_id: &'static str, count: usize) -> BenchReport {
    const WARMUP: usize = 5;
    const MEASURED: usize = 40;

    let targets: [usize; 10] = [
        0,
        count / 2,
        (3 * count) / 4,
        count / 4,
        (9 * count) / 10,
        count / 8,
        (5 * count) / 8,
        (7 * count) / 8,
        (7 * count) / 20,
        count.saturating_sub(20),
    ];
    let target_keys: Vec<String> = targets.iter().map(|i| format!("row-{i}")).collect();

    let mut rt = Runtime::new(B3State { count }, b3_view, (1280.0, 800.0), Env::new(true, 2.0));
    rt.frame(0.0);

    let mut peak_rss = phys_footprint_mib();
    let mut samples_ms = Vec::with_capacity(MEASURED);
    for iter in 0..(WARMUP + MEASURED) {
        let key = &target_keys[iter % target_keys.len()];
        let t0 = Instant::now();
        rt.update_if(|_, tx| {
            tx.scroll_key_to(key.as_str(), 0.0);
            false
        });
        rt.frame(DT_120HZ);
        let dt_ms = t0.elapsed().as_secs_f64() * 1e3;

        if iter >= WARMUP {
            samples_ms.push(dt_ms);
            peak_rss = peak_rss.max(phys_footprint_mib());
        }
    }

    let elements = rt.elements();
    let mounted = elements
        .iter()
        .filter(|e| e.key.as_deref().is_some_and(|k| k.starts_with("row-")))
        .count();
    let maxrss = ru_maxrss_mib();
    BenchReport::from_samples(
        bench_id,
        &samples_ms,
        None,
        0,
        mounted,
        peak_rss,
        format!("total_rows={count},elements={},ru_maxrss_mib={maxrss:.2}", elements.len()),
    )
}
