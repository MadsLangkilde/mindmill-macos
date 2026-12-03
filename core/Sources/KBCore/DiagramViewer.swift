import Foundation

/// A diagram on its own page to look at closely: drawn with Mermaid, with zoom (buttons, pinch, scroll, keys) and
/// dragging to move around. The Android app keeps the same page in its assets (`diagram.html`).
public enum DiagramViewer {
    public enum Mode: String { case full, thumb }

    /// The page for [source]; `theme` is `light` or `dark` to force one, or nil to follow the system.
    public static func page(source: String, theme: String? = nil, mode: Mode = .full) -> String {
        template
            .replacingOccurrences(of: "{{THEME}}", with: theme ?? "auto")
            .replacingOccurrences(of: "{{MODE}}", with: mode.rawValue)
            .replacingOccurrences(of: "{{SOURCE}}", with: escape(source))
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static let template = #"""
<!doctype html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<meta name="color-scheme" content="light dark">
<style>
:root { --bg: #ffffff; --fg: #1d1d1f; --muted: #6e6e73; --border: rgba(0,0,0,.14); --button: rgba(0,0,0,.05); }
:root.dark { --bg: #1c1c1e; --fg: #ececee; --muted: #a1a1a6; --border: rgba(255,255,255,.18); --button: rgba(255,255,255,.08); }
html, body { margin: 0; height: 100%; background: var(--bg); color: var(--fg); overflow: hidden;
             font: 14px -apple-system, BlinkMacSystemFont, system-ui, "Roboto", sans-serif; }
body { display: flex; flex-direction: column; touch-action: none; -webkit-user-select: none; user-select: none; }
#bar { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; padding: 8px 12px; border-bottom: 1px solid var(--border); }
#bar button { font: inherit; min-width: 40px; min-height: 34px; padding: 4px 12px; border-radius: 8px;
              border: 1px solid var(--border); background: var(--button); color: inherit; }
#zoom { min-width: 3.6em; text-align: center; font-variant-numeric: tabular-nums; }
#hint { color: var(--muted); font-size: 12px; margin-left: 4px; }
#stage { flex: 1; position: relative; overflow: hidden; cursor: grab; }
#stage.dragging { cursor: grabbing; }
#canvas { position: absolute; left: 0; top: 0; transform-origin: 0 0; }
#canvas svg { display: block; max-width: none !important; height: auto; }
#src { margin: 0; padding: 16px; white-space: pre-wrap; font: 12px ui-monospace, Menlo, monospace; }
.thumb { background: transparent; }
.thumb #bar { display: none; }
.thumb #stage { cursor: zoom-in; }
</style></head>
<body>
<div id="bar">
  <button id="out" title="Zoom out" aria-label="Zoom out">−</button>
  <span id="zoom">100%</span>
  <button id="in" title="Zoom in" aria-label="Zoom in">+</button>
  <button id="fit" title="Show all of it">Fit</button>
  <button id="one" title="Actual size">1:1</button>
  <span id="hint">Pinch or scroll to zoom, drag to move</span>
</div>
<div id="stage"><div id="canvas"><pre id="src" class="mermaid">{{SOURCE}}</pre></div></div>
<script>
(function () {
  var forced = '{{THEME}}';
  var dark = forced === 'dark' || (forced !== 'light' && matchMedia('(prefers-color-scheme: dark)').matches);
  if (dark) document.documentElement.classList.add('dark');
  if ('{{MODE}}' === 'thumb') { document.body.classList.add('thumb'); document.documentElement.classList.add('thumb'); }
  window.__mindmillDark = dark;
})();
</script>
<script src="https://cdn.jsdelivr.net/npm/mermaid@11.4.1/dist/mermaid.min.js"></script>
<script>
(function () {
  var stage = document.getElementById('stage'), canvas = document.getElementById('canvas');
  var label = document.getElementById('zoom'), thumb = document.body.classList.contains('thumb');
  var s = 1, x = 0, y = 0, MIN = 0.1, MAX = 8;
  function clamp(v) { return Math.max(MIN, Math.min(MAX, v)); }
  function apply() {
    canvas.style.transform = 'translate(' + x + 'px,' + y + 'px) scale(' + s + ')';
    label.textContent = Math.round(s * 100) + '%';
  }
  function natural() { return { w: canvas.offsetWidth || 1, h: canvas.offsetHeight || 1 }; }
  function fit() {
    var r = stage.getBoundingClientRect(), n = natural();
    s = Math.min(r.width / n.w, r.height / n.h) * (thumb ? 1 : 0.94);
    if (!thumb) s = clamp(s);
    x = (r.width - n.w * s) / 2; y = (r.height - n.h * s) / 2; apply();
  }
  function actual() {
    var r = stage.getBoundingClientRect(), n = natural();
    s = 1; x = (r.width - n.w) / 2; y = Math.max(0, (r.height - n.h) / 2); apply();
  }
  function zoomAt(f, cx, cy) {
    var to = clamp(s * f); x = cx - (cx - x) * to / s; y = cy - (cy - y) * to / s; s = to; apply();
  }
  function centre() { var r = stage.getBoundingClientRect(); return [r.width / 2, r.height / 2]; }
  document.getElementById('in').onclick = function () { var c = centre(); zoomAt(1.4, c[0], c[1]); };
  document.getElementById('out').onclick = function () { var c = centre(); zoomAt(1 / 1.4, c[0], c[1]); };
  document.getElementById('fit').onclick = fit;
  document.getElementById('one').onclick = actual;
  window.addEventListener('resize', function () { if (thumb) fit(); });
  if (!thumb) {
    stage.addEventListener('wheel', function (e) {
      e.preventDefault();
      var r = stage.getBoundingClientRect(), cx = e.clientX - r.left, cy = e.clientY - r.top;
      var mouse = e.deltaMode !== 0 || (e.deltaX === 0 && Number.isInteger(e.deltaY) && Math.abs(e.deltaY) >= 40);
      if (e.ctrlKey || mouse) zoomAt(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0025)), cx, cy);
      else { x -= e.deltaX; y -= e.deltaY; apply(); }
    }, { passive: false });
    var last = 1;
    stage.addEventListener('gesturestart', function (e) { e.preventDefault(); last = 1; });
    stage.addEventListener('gesturechange', function (e) {
      e.preventDefault();
      var r = stage.getBoundingClientRect(); zoomAt(e.scale / last, e.clientX - r.left, e.clientY - r.top); last = e.scale;
    });
    var pointers = {}, pinch = null, pan = null;
    function points() { return Object.keys(pointers).map(function (k) { return pointers[k]; }); }
    stage.addEventListener('pointerdown', function (e) {
      stage.setPointerCapture(e.pointerId); pointers[e.pointerId] = { x: e.clientX, y: e.clientY };
      var p = points();
      if (p.length === 1) { pan = { x: e.clientX - x, y: e.clientY - y }; stage.classList.add('dragging'); }
      if (p.length === 2) { pan = null; pinch = { d: Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y) }; }
    });
    stage.addEventListener('pointermove', function (e) {
      if (!pointers[e.pointerId]) return;
      pointers[e.pointerId] = { x: e.clientX, y: e.clientY };
      var p = points();
      if (p.length === 2 && pinch) {
        var d = Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y), r = stage.getBoundingClientRect();
        zoomAt(d / pinch.d, (p[0].x + p[1].x) / 2 - r.left, (p[0].y + p[1].y) / 2 - r.top); pinch.d = d;
      } else if (pan) { x = e.clientX - pan.x; y = e.clientY - pan.y; apply(); }
    });
    function up(e) {
      delete pointers[e.pointerId]; pinch = null; stage.classList.remove('dragging');
      var p = points(); pan = p.length === 1 ? { x: p[0].x - x, y: p[0].y - y } : null;
    }
    stage.addEventListener('pointerup', up); stage.addEventListener('pointercancel', up);
    stage.addEventListener('dblclick', function (e) { var r = stage.getBoundingClientRect(); zoomAt(2, e.clientX - r.left, e.clientY - r.top); });
    document.addEventListener('keydown', function (e) {
      var c = centre();
      if (e.key === '+' || e.key === '=') zoomAt(1.4, c[0], c[1]);
      else if (e.key === '-') zoomAt(1 / 1.4, c[0], c[1]);
      else if (e.key === '0') fit();
      else if (e.key === '1') actual();
    });
  }
  function ready() {
    var svg = canvas.querySelector('svg'), vb = svg && svg.viewBox && svg.viewBox.baseVal;
    if (vb && vb.width) {
      svg.setAttribute('width', vb.width); svg.setAttribute('height', vb.height); svg.style.maxWidth = 'none';
      document.getElementById('src').style.padding = '12px';
    }
    fit(); requestAnimationFrame(fit);
  }
  if (window.mermaid) {
    mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: window.__mindmillDark ? 'dark' : 'default' });
    mermaid.run({ nodes: [document.getElementById('src')] }).then(ready, ready);
  } else ready();
})();
</script>
</body></html>
"""#
}
