"""instrument.py <repo root>: scratch diagnostics for builder CD (never shipped). Adds
documents/render_count.rs and one render_count::hit("View") call at the top of each notes view's
render, found by pattern so it applies to every arm the same way. Prints what it changed."""
import pathlib
import re
import shutil
import sys

root = pathlib.Path(sys.argv[1])
here = pathlib.Path(__file__).resolve().parent
docs = root / "apps/desktop-gpui/src/meetings_ui/documents"
shutil.copy(here / "render_count.rs", docs / "render_count.rs")
mod = root / "apps/desktop-gpui/src/meetings_ui/documents.rs"
text = mod.read_text()
if "mod render_count;" not in text:
    mod.write_text("pub mod render_count;\n" + text)

views = {
    "window.rs": "DocumentsWindow",
    "pane.rs": "Pane",
    "transcript.rs": "TranscriptView",
    "bar.rs": "RecordingBar",
    "ask.rs": "AskPanel",
    "sidebar.rs": "Sidebar",
}
extra = {"transcript.rs": ["LinesView"], "pane.rs": ["HeaderView"]}
done = []
for file, view in views.items():
    path = docs / file
    src = path.read_text()
    for name in [view] + extra.get(file, []):
        pattern = re.compile(
            r"(impl Render for " + name + r" \{\s*fn render\(&mut self,[^)]*\)\s*->\s*impl IntoElement\s*\{\n)"
        )
        src, n = pattern.subn(
            r'\1        crate::meetings_ui::documents::render_count::hit("' + name + '");\n', src, count=1
        )
        done.append(f"{name}:{n}")
    path.write_text(src)
src = root / "apps/desktop-gpui/src"
for file, names in {"main_window.rs": ["MainWindow"], "editor_window.rs": ["EditorWindow", "EditorSectionView", "PreviewFrameView"]}.items():
    path = src / file
    text = path.read_text()
    for name in names:
        pattern = re.compile(
            r"(impl Render for " + name + r" \{\s*fn render\(&mut self,[^)]*\)\s*->\s*impl IntoElement\s*\{\n)"
        )
        text, n = pattern.subn(
            r'\1        crate::meetings_ui::documents::render_count::hit("' + name + '");\n', text, count=1
        )
        done.append(f"{name}:{n}")
    path.write_text(text)
print("instrumented", " ".join(done))
if any(d.endswith(":0") for d in done):
    sys.exit("a view was not found")
