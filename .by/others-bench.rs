// others-bench [calls]: the cost of cap_meeting_platform::others_playing() (Core Audio's process list
// and each process's output state), timed per call: mean, p50, p95, max, plus the audio process
// count and what it returned. Scratch, builder BY; never landed.
#[cfg(target_os = "macos")]
fn main() {
    let calls: usize = std::env::args().nth(1).and_then(|v| v.parse().ok()).unwrap_or(200);
    let mut us = Vec::with_capacity(calls);
    let mut last = None;
    for _ in 0..calls {
        let t = std::time::Instant::now();
        last = cap_meeting_platform::others_playing();
        us.push(t.elapsed().as_secs_f64() * 1e6);
    }
    us.sort_by(|a, b| a.total_cmp(b));
    let pct = |p: f64| us[((us.len() - 1) as f64 * p).round() as usize];
    let mean = us.iter().sum::<f64>() / us.len() as f64;
    let procs = cidre::core_audio::System::processes().map(|p| p.len()).unwrap_or(0);
    println!(
        "others_playing calls={calls} processes={procs} result={last:?} mean_us={mean:.0} p50_us={:.0} p95_us={:.0} max_us={:.0}",
        pct(0.5),
        pct(0.95),
        pct(1.0)
    );
}

#[cfg(not(target_os = "macos"))]
fn main() {}
