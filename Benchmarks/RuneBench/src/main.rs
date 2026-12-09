//! Standalone Rune release benchmark harness (`rune-fw-bench`) for Doc 13.
//!
//! Usage:
//!   rune-fw-bench --bench <b1_1k|b1_5k|b2|b3_100k|b3_1m|b4|b5|b6>

mod cpu_workloads;
mod gpu;
mod gpu_workloads;
mod metrics;

use std::time::Instant;

fn parse_bench_arg() -> Result<String, String> {
    let mut args = std::env::args().skip(1);
    let mut bench: Option<String> = None;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--bench" => {
                let value = args
                    .next()
                    .ok_or_else(|| "missing value after --bench".to_string())?;
                bench = Some(value);
            }
            other if other.starts_with("--bench=") => {
                bench = Some(other.trim_start_matches("--bench=").to_string());
            }
            other => {
                return Err(format!("unknown argument: {other}"));
            }
        }
    }
    bench.ok_or_else(|| {
        "usage: rune-fw-bench --bench <b1_1k|b1_5k|b2|b3_100k|b3_1m|b4|b5|b6>".to_string()
    })
}

fn main() {
    let process_t0 = Instant::now();
    let bench = match parse_bench_arg() {
        Ok(b) => b,
        Err(msg) => {
            eprintln!("{msg}");
            std::process::exit(2);
        }
    };

    let report = match bench.as_str() {
        "b1_1k" => cpu_workloads::run_b1("b1_1k", 20, 50, 60),
        "b1_5k" => cpu_workloads::run_b1("b1_5k", 50, 100, 30),
        "b2" => cpu_workloads::run_b2(),
        "b3_100k" => cpu_workloads::run_b3("b3_100k", 100_000),
        "b3_1m" => cpu_workloads::run_b3("b3_1m", 1_000_000),
        "b4" => gpu_workloads::run_b4(),
        "b5" => gpu_workloads::run_b5(),
        "b6" => gpu_workloads::run_b6(process_t0),
        other => {
            eprintln!(
                "unknown --bench '{other}'; expected one of: b1_1k, b1_5k, b2, b3_100k, b3_1m, b4, b5, b6"
            );
            std::process::exit(2);
        }
    };

    println!("{}", report.to_json_line());
}
