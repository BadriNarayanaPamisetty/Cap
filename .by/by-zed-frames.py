"""by-zed-frames.py <zed-cap root>: scratch instrumentation for the Windows renderer (never landed).
- Every frame slower than 30 ms logs its make-up (path batches/paths/vertices, backdrop blurs, quads,
  sprites) and its CPU time from draw() through present().
- BY_NO_PATH_MSAA=1: path intermediate texture with 1 sample instead of 4 (no resolve cost).
- BY_NO_BLUR=1: backdrop blurs skipped.
Runtime switches so one build A/Bs each suspect on the same box."""
import sys

p = sys.argv[1] + "/crates/gpui_windows/src/directx_renderer.rs"
s = open(p).read()


def sub(old, new):
    global s
    assert s.count(old) == 1, old[:60]
    s = s.replace(old, new)


sub('''        self.pre_draw(&match background_appearance {''', '''        let by_started = std::time::Instant::now();
        let by_no_blur = std::env::var_os("BY_NO_BLUR").is_some();
        let mut by_path_batches = 0u32;
        let mut by_path_vertices = 0usize;
        self.pre_draw(&match background_appearance {''')
sub('''                self.draw_backdrop_blur(blur)?;
            }
            let _annotation''', '''                if !by_no_blur {
                    self.draw_backdrop_blur(blur)?;
                }
            }
            let _annotation''')
sub('''                    let paths = &scene.paths[range];
                    self.draw_paths_to_intermediate(paths)?;''', '''                    let paths = &scene.paths[range];
                    by_path_batches += 1;
                    by_path_vertices += paths.iter().map(|p| p.vertices.len()).sum::<usize>();
                    self.draw_paths_to_intermediate(paths)?;''')
sub('''        for blur in pending_blurs {
            self.draw_backdrop_blur(blur)?;
        }
        self.present()''', '''        for blur in pending_blurs {
            if !by_no_blur {
                self.draw_backdrop_blur(blur)?;
            }
        }
        let by_result = self.present();
        let by_ms = by_started.elapsed().as_secs_f64() * 1000.0;
        if by_ms > 30.0 {
            log::info!(target: "by_frame", "by frame ms={by_ms:.1} path_batches={by_path_batches} paths={} path_vertices={by_path_vertices} blurs={} quads={} shadows={} mono={} subpixel={} poly={} surfaces={}",
                scene.paths.len(), scene.backdrop_blurs.len(), scene.quads.len(), scene.shadows.len(),
                scene.monochrome_sprites.len(), scene.subpixel_sprites.len(), scene.polychrome_sprites.len(), scene.surfaces.len());
        }
        by_result''')
sub('''            SampleDesc: DXGI_SAMPLE_DESC {
                Count: PATH_MULTISAMPLE_COUNT,
                Quality: D3D11_STANDARD_MULTISAMPLE_PATTERN.0 as u32,
            },''', '''            SampleDesc: if std::env::var_os("BY_NO_PATH_MSAA").is_some() {
                DXGI_SAMPLE_DESC { Count: 1, Quality: 0 }
            } else {
                DXGI_SAMPLE_DESC {
                    Count: PATH_MULTISAMPLE_COUNT,
                    Quality: D3D11_STANDARD_MULTISAMPLE_PATTERN.0 as u32,
                }
            },''')
sub('''            devices.device_context.ResolveSubresource(
                &resources.path_intermediate_texture,
                0,
                &resources.path_intermediate_msaa_texture,
                0,
                RENDER_TARGET_FORMAT,
            );''', '''            if std::env::var_os("BY_NO_PATH_MSAA").is_some() {
                devices.device_context.CopyResource(
                    &resources.path_intermediate_texture,
                    &resources.path_intermediate_msaa_texture,
                );
            } else {
                devices.device_context.ResolveSubresource(
                    &resources.path_intermediate_texture,
                    0,
                    &resources.path_intermediate_msaa_texture,
                    0,
                    RENDER_TARGET_FORMAT,
                );
            }''')
open(p, "w").write(s)
print("by-zed-frames: applied")
