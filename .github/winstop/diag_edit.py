import pathlib, sys

root = pathlib.Path(sys.argv[1])
m4s = root / "crates/recording/src/output_pipeline/win_fragmented_m4s.rs"
core = root / "crates/recording/src/output_pipeline/core.rs"


def sub(path, old, new):
    text = path.read_text()
    n = text.count(old)
    if n < 1:
        raise SystemExit(f"{path.name}: {old[:70]!r} not found")
    print(f"{path.name}: {n} match(es), replacing first: {old.strip()[:50]!r}")
    path.write_text(text.replace(old, new, 1))


DIAG = '''
pub(crate) mod winstop_diag {
    use std::sync::atomic::{AtomicU64, AtomicU8, Ordering::Relaxed};
    pub static SENT: AtomicU64 = AtomicU64::new(0);
    pub static DEQ: AtomicU64 = AtomicU64::new(0);
    pub static ENC: AtomicU64 = AtomicU64::new(0);
    pub static REP: AtomicU64 = AtomicU64::new(0);
    pub static PHASE: AtomicU8 = AtomicU8::new(0);
    pub static SEND_MAX_US: AtomicU64 = AtomicU64::new(0);
    pub static SEND_TOTAL_US: AtomicU64 = AtomicU64::new(0);
    pub static QF_MAX_US: AtomicU64 = AtomicU64::new(0);
    pub static QF_TOTAL_US: AtomicU64 = AtomicU64::new(0);
    pub static CONV_TOTAL_US: AtomicU64 = AtomicU64::new(0);
    pub fn snap() -> String {
        let sent = SENT.load(Relaxed);
        let deq = DEQ.load(Relaxed);
        format!(
            "sent={} deq={} backlog={} enc={} rep={} phase={} send_max_us={} send_total_ms={} qf_max_us={} qf_total_ms={} conv_total_ms={}",
            sent,
            deq,
            sent.saturating_sub(deq),
            ENC.load(Relaxed),
            REP.load(Relaxed),
            PHASE.load(Relaxed),
            SEND_MAX_US.load(Relaxed),
            SEND_TOTAL_US.load(Relaxed) / 1000,
            QF_MAX_US.load(Relaxed),
            QF_TOTAL_US.load(Relaxed) / 1000,
            CONV_TOTAL_US.load(Relaxed) / 1000,
        )
    }
    pub fn monitor(label: &'static str) {
        let start = std::time::Instant::now();
        std::thread::spawn(move || {
            while PHASE.load(Relaxed) != 5 && start.elapsed().as_secs() < 400 {
                tracing::warn!("WINSTOP_DIAG {label} t_ms={} {}", start.elapsed().as_millis(), snap());
                std::thread::sleep(std::time::Duration::from_millis(500));
            }
            tracing::warn!("WINSTOP_DIAG {label} monitor end t_ms={} {}", start.elapsed().as_millis(), snap());
        });
    }
}
'''

sub(m4s, "const DEFAULT_MUXER_BUFFER_SIZE: usize = 240;", DIAG + "\nconst DEFAULT_MUXER_BUFFER_SIZE: usize = 240;")

sub(m4s, '''    fn stop(&mut self) {
        if let Some(state) = &self.state
            && let Err(e) = state.video_tx.send(None)
        {
            trace!("Windows M4S encoder channel already closed during stop: {e}");
        }
    }

    fn finish(&mut self, timestamp: Duration) -> anyhow::Result<anyhow::Result<()>> {
        if let Some(mut state) = self.state.take()
            && let Err(error) = finish_segmented_encoder_impl(
                &mut state,
                timestamp,
                "Windows M4S encoder",''', '''    fn stop(&mut self) {
        warn!("WINSTOP_DIAG muxer stop begin {}", winstop_diag::snap());
        let diag_t = std::time::Instant::now();
        if let Some(state) = &self.state
            && let Err(e) = state.video_tx.send(None)
        {
            trace!("Windows M4S encoder channel already closed during stop: {e}");
        }
        warn!("WINSTOP_DIAG muxer stop end send_none_ms={} {}", diag_t.elapsed().as_millis(), winstop_diag::snap());
    }

    fn finish(&mut self, timestamp: Duration) -> anyhow::Result<anyhow::Result<()>> {
        warn!("WINSTOP_DIAG muxer finish begin {}", winstop_diag::snap());
        winstop_diag::monitor("finish");
        let diag_t = std::time::Instant::now();
        let diag_res = self.diag_finish(timestamp);
        warn!("WINSTOP_DIAG muxer finish end ms={} ok={} {}", diag_t.elapsed().as_millis(), matches!(diag_res, Ok(Ok(()))), winstop_diag::snap());
        diag_res
    }

    fn set_health_sender(&mut self, tx: HealthSender) {
        self.health_tx.set(tx);
        self.frame_drops.health_tx = self.health_tx.clone();
    }
}

impl WindowsFragmentedM4SMuxer {
    fn diag_finish(&mut self, timestamp: Duration) -> anyhow::Result<anyhow::Result<()>> {
        if let Some(mut state) = self.state.take()
            && let Err(error) = finish_segmented_encoder_impl(
                &mut state,
                timestamp,
                "Windows M4S encoder",''')

sub(m4s, '''        Ok(Ok(()))
    }

    fn set_health_sender(&mut self, tx: HealthSender) {
        self.health_tx.set(tx);
        self.frame_drops.health_tx = self.health_tx.clone();
    }
}

impl WindowsFragmentedM4SMuxer {
    fn start_encoder''', '''        Ok(Ok(()))
    }
}

impl WindowsFragmentedM4SMuxer {
    fn start_encoder''')

sub(m4s, '''                        Ok(mut enc) => {
                            let result = enc.queue_frame(ffmpeg_frame, timestamp);
                            report_encode_result(
                                &mut enc,
                                result,
                                &encode_failures,
                                &encode_drops,
                                &health_tx,
                                "screen",
                            )''', '''                        Ok(mut enc) => {
                            winstop_diag::PHASE.store(2, std::sync::atomic::Ordering::Relaxed);
                            let qf_t = std::time::Instant::now();
                            let result = enc.queue_frame(ffmpeg_frame, timestamp);
                            let qf_us = qf_t.elapsed().as_micros() as u64;
                            winstop_diag::QF_MAX_US.fetch_max(qf_us, std::sync::atomic::Ordering::Relaxed);
                            winstop_diag::QF_TOTAL_US.fetch_add(qf_us, std::sync::atomic::Ordering::Relaxed);
                            winstop_diag::ENC.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                            report_encode_result(
                                &mut enc,
                                result,
                                &encode_failures,
                                &encode_drops,
                                &health_tx,
                                "screen",
                            )''')

sub(m4s, '''                loop {
                    if matches!(
                        disk_monitor.poll(&base_path, &health_tx),''', '''                let mut diag_last = std::time::Instant::now();
                loop {
                    if diag_last.elapsed() >= Duration::from_secs(5) {
                        diag_last = std::time::Instant::now();
                        warn!("WINSTOP_DIAG periodic {}", winstop_diag::snap());
                    }
                    winstop_diag::PHASE.store(0, std::sync::atomic::Ordering::Relaxed);
                    if matches!(
                        disk_monitor.poll(&base_path, &health_tx),''')

sub(m4s, '''                    let (ffmpeg_frame, timestamp) = match pacer.next(&video_rx, &pause_flag) {
                        Paced::Frame(frame, ts) => match frame.as_ffmpeg() {
                            Ok(f) => {''', '''                    let (ffmpeg_frame, timestamp) = match pacer.next(&video_rx, &pause_flag) {
                        Paced::Frame(frame, ts) => match {
                            winstop_diag::DEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                            winstop_diag::PHASE.store(1, std::sync::atomic::Ordering::Relaxed);
                            let conv_t = std::time::Instant::now();
                            let r = frame.as_ffmpeg();
                            winstop_diag::CONV_TOTAL_US.fetch_add(conv_t.elapsed().as_micros() as u64, std::sync::atomic::Ordering::Relaxed);
                            r
                        } {
                            Ok(f) => {''')

sub(m4s, '''                        Paced::Repeat(ts) => {
                            let Some(f) = &last_ffmpeg_frame else {
                                continue;
                            };
                            duplicated_frames += 1;''', '''                        Paced::Repeat(ts) => {
                            let Some(f) = &last_ffmpeg_frame else {
                                continue;
                            };
                            winstop_diag::REP.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                            duplicated_frames += 1;''')

sub(m4s, '''                        Paced::End => {
                            let mut drained = 0u64;''', '''                        Paced::End => {
                            winstop_diag::PHASE.store(3, std::sync::atomic::Ordering::Relaxed);
                            warn!("WINSTOP_DIAG encoder saw end {}", winstop_diag::snap());
                            let mut drained = 0u64;''')

sub(m4s, '''                if total_frames > 0 {
                    debug!(
                        total_frames = total_frames,
                        duplicated_frames = duplicated_frames,''', '''                winstop_diag::PHASE.store(4, std::sync::atomic::Ordering::Relaxed);
                warn!("WINSTOP_DIAG encoder loop exited {}", winstop_diag::snap());
                if total_frames > 0 {
                    debug!(
                        total_frames = total_frames,
                        duplicated_frames = duplicated_frames,''')

sub(m4s, '''                        "Windows M4S encoder timing summary (using SegmentedVideoEncoder)"
                    );
                }

                Ok(())
            })?;''', '''                        "Windows M4S encoder timing summary (using SegmentedVideoEncoder)"
                    );
                }

                winstop_diag::PHASE.store(5, std::sync::atomic::Ordering::Relaxed);
                warn!("WINSTOP_DIAG encoder thread returning {}", winstop_diag::snap());
                Ok(())
            })?;''')

sub(m4s, '''        if let Some(state) = &self.state {
            match state.video_tx.send(Some((frame.frame, adjusted_timestamp))) {
                Ok(()) => {
                    self.frame_drops.record_frame();''', '''        if let Some(state) = &self.state {
            let send_t = std::time::Instant::now();
            let send_res = state.video_tx.send(Some((frame.frame, adjusted_timestamp)));
            let send_us = send_t.elapsed().as_micros() as u64;
            winstop_diag::SEND_MAX_US.fetch_max(send_us, std::sync::atomic::Ordering::Relaxed);
            winstop_diag::SEND_TOTAL_US.fetch_add(send_us, std::sync::atomic::Ordering::Relaxed);
            match send_res {
                Ok(()) => {
                    winstop_diag::SENT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    self.frame_drops.record_frame();''')

sub(core, '''        .then(async move |(res, tasks_exited)| {
            let muxer = muxer.lock_owned().await;''', '''        .then(async move |(res, tasks_exited)| {
            warn!(tasks_exited, ok = res.is_ok(), path = %path_for_diag.display(), "WINSTOP_DIAG pipeline tasks finished");
            let muxer = muxer.lock_owned().await;
            warn!(path = %path_for_diag.display(), "WINSTOP_DIAG muxer locked for finish");''')

sub(core, '''    let task_scope = scope.clone();
    let capture_exit = setup_ctx.capture_exit.clone();
    tokio::spawn(async move {''', '''    let task_scope = scope.clone();
    let capture_exit = setup_ctx.capture_exit.clone();
    let path_for_diag = path.to_path_buf();
    tokio::spawn(async move {''')

sub(core, '''            const PIPELINE_STOP_TIMEOUT: Duration = Duration::from_secs(10);
            match tokio::time::timeout(PIPELINE_STOP_TIMEOUT, self.done_fut.clone()).await {''', '''            const PIPELINE_STOP_TIMEOUT: Duration = Duration::from_secs(10);
            warn!(path = %self.path.display(), "WINSTOP_DIAG stop_with_outcome waiting");
            let diag_t = Instant::now();
            let diag_r = tokio::time::timeout(PIPELINE_STOP_TIMEOUT, self.done_fut.clone()).await;
            warn!(path = %self.path.display(), ms = diag_t.elapsed().as_millis() as u64, timed_out = diag_r.is_err(), "WINSTOP_DIAG stop_with_outcome done");
            match diag_r {''')

print("diag edit applied")
