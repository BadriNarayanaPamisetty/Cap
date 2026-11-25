use webrtc_audio_processing::*;
use webrtc_audio_processing_config::{Config, EchoCanceller};

fn main() {
    let ap = Processor::new(48_000).unwrap();
    ap.set_config(Config { echo_canceller: Some(EchoCanceller::default()), ..Default::default() });
    let n = ap.num_samples_per_frame();
    let mut total = 0.0f32;
    for f in 0..100 {
        let mut render = vec![(0..n).map(|i| ((f * n + i) as f32 / 40.0).cos() * 0.4).collect::<Vec<f32>>()];
        let mut capture = vec![(0..n).map(|i| ((f * n + i) as f32 / 20.0).sin() * 0.4 + render[0][i] * 0.2).collect::<Vec<f32>>()];
        ap.process_render_frame(&mut render).unwrap();
        ap.process_capture_frame(&mut capture).unwrap();
        total += capture[0].iter().map(|x| x.abs()).sum::<f32>();
    }
    println!("ok {total:.3}");
}
