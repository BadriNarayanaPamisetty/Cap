"""by-welcome-log.py <repo root>: scratch log for the Welcome screen (never landed). tick_welcome runs on
every Welcome render; once a second it logs how many renders happened and why the scene asked for frames."""
import sys

p = sys.argv[1] + "/apps/desktop-gpui/src/onboarding_window.rs"
s = open(p).read()
anchor = """            || welcome_scene_moves(self.animated, self.reduce_motion, software);
"""
assert s.count(anchor) == 1
s = s.replace(anchor, anchor + """        {
            use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
            static RENDERS: AtomicU64 = AtomicU64::new(0);
            static LAST: std::sync::Mutex<Option<std::time::Instant>> = std::sync::Mutex::new(None);
            let renders = RENDERS.fetch_add(1, Relaxed) + 1;
            let mut last = LAST.lock().unwrap();
            if last.is_none_or(|at| at.elapsed().as_secs_f32() >= 1.0) {
                *last = Some(now);
                tracing::info!(target: "by_welcome", renders, software, running, entering,
                    focused = self.animated, reduce = self.reduce_motion,
                    exiting = self.welcome_exit_at.is_some(),
                    specs = ?window.gpu_specs().map(|s| (s.is_software_emulated, s.device_name)),
                    "by welcome tick");
            }
        }
""")
open(p, "w").write(s)
print("by-welcome-log: applied")
