//! Scratch diagnostics for builder CD (never shipped): counts how often each notes view renders and,
//! with CAP_GPUI_RENDER_COUNTS set, prints the counts every 10 s ("RENDER COUNTS ...").
use std::collections::BTreeMap;
use std::sync::{Mutex, Once};

static COUNTS: Mutex<BTreeMap<&'static str, u64>> = Mutex::new(BTreeMap::new());
static START: Once = Once::new();

pub fn hit(name: &'static str) {
    if std::env::var_os("CAP_GPUI_RENDER_COUNTS").is_none() {
        return;
    }
    START.call_once(|| {
        std::thread::spawn(|| {
            let started = std::time::Instant::now();
            loop {
                std::thread::sleep(std::time::Duration::from_secs(10));
                let counts = COUNTS.lock().map(|c| c.clone()).unwrap_or_default();
                let line: Vec<String> = counts.iter().map(|(k, v)| format!("{k}={v}")).collect();
                println!("RENDER COUNTS t={} {}", started.elapsed().as_secs(), line.join(" "));
            }
        });
    });
    if let Ok(mut counts) = COUNTS.lock() {
        *counts.entry(name).or_insert(0) += 1;
    }
}
