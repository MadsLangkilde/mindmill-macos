import Foundation

/// What a session shows the user to choose between: images or web pages, one per option, from a ```previews block
/// (`Title | /path/to/file` per line), usually just before its ```choices block. The engine copies them into a
/// folder of their own with a slideshow page (`index.html`) every app shows the same way.
public struct ChoicePreview: Equatable, Sendable {
    public enum Kind: String, Sendable { case image, page }

    public var title: String
    public var path: String

    public init(title: String, path: String) {
        self.title = title
        self.path = path
    }

    public var kind: Kind? { Self.kind(of: path) }

    public static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg"]
    public static let pageTypes: Set<String> = ["html", "htm"]
    /// What a page may load beside it.
    public static let assetTypes: Set<String> = imageTypes.union(["css", "js", "json", "woff", "woff2", "ttf", "otf", "mp4", "webm"])

    public static func kind(of path: String) -> Kind? {
        let ext = (path as NSString).pathExtension.lowercased()
        if imageTypes.contains(ext) { return .image }
        if pageTypes.contains(ext) { return .page }
        return nil
    }

    /// The lines of a ```previews block: `Title | path`, or a bare path titled by its file name.
    public static func parse(lines: [String]) -> [ChoicePreview] {
        lines.compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) { line = String(line.dropFirst(marker.count)) }
            guard !line.isEmpty else { return nil }
            let parts = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            let path = (parts.count > 1 ? parts.dropFirst().joined(separator: "|") : parts[0])
                .trimmingCharacters(in: CharacterSet(charactersIn: " `\"'"))
            guard !path.isEmpty else { return nil }
            let title = parts.count > 1 && !parts[0].isEmpty ? parts[0] : (path as NSString).lastPathComponent
            return ChoicePreview(title: title, path: path)
        }
    }

    /// Every preview in a reply, from all its ```previews blocks.
    public static func all(in text: String) -> [ChoicePreview] {
        MarkdownBlocks.parse(text).flatMap { block -> [ChoicePreview] in
            if case .previews(let list) = block { return list }
            return []
        }
    }

    /// The folder id of one reply's previews: stable, and safe as a delivery id (`preview.get`).
    public static func folderID(session: String, item: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for b in (session + "/" + item).utf8 { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
        return "pv-" + String(hash, radix: 16)
    }

    /// The files a page names next to it (`src=`, `href=`, `url(…)`), to copy along: relative, inside its folder,
    /// of an asset type.
    public static func pageAssets(_ html: String) -> [String] {
        let patterns = [#"(?:src|href)\s*=\s*["']([^"'#?]+)"#, #"url\(\s*["']?([^"')#?]+)"#]
        var out: [String] = []
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { continue }
            for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let r = Range(m.range(at: 1), in: html) else { continue }
                let ref = String(html[r]).trimmingCharacters(in: .whitespaces)
                let ext = (ref as NSString).pathExtension.lowercased()
                guard !ref.isEmpty, !ref.contains(":"), !ref.hasPrefix("/"), !ref.hasPrefix("//"),
                      !ref.split(separator: "/").contains(".."), assetTypes.contains(ext), !out.contains(ref) else { continue }
                out.append(ref)
            }
        }
        return out
    }

    // MARK: The slideshow

    /// One slide of the slideshow: `src` relative to it; nil when the file couldn't be found.
    public struct Slide: Equatable, Sendable {
        public var title: String
        public var src: String?
        public var kind: Kind
        public var missing: String?

        public init(title: String, src: String?, kind: Kind, missing: String? = nil) {
            self.title = title
            self.src = src
            self.kind = kind
            self.missing = missing
        }
    }

    /// A page showing the options one at a time, to flip through (buttons, arrow keys, swipe) and zoom (buttons,
    /// pinch, wheel, double-click), light or dark with the system.
    public static func slideshow(_ slides: [Slide], title: String = "Options") -> String {
        let json = slides.map { s -> String in
            func q(_ v: String?) -> String {
                guard let v else { return "null" }
                let data = (try? JSONSerialization.data(withJSONObject: [v], options: [])) ?? Data("[\"\"]".utf8)
                return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
            }
            return "{\"title\":\(q(s.title)),\"src\":\(q(s.src)),\"kind\":\(q(s.kind.rawValue)),\"missing\":\(q(s.missing))}"
        }.joined(separator: ",")
        return slideshowTemplate
            .replacingOccurrences(of: "{{TITLE}}", with: escape(title))
            .replacingOccurrences(of: "{{SLIDES}}", with: "[" + json.replacingOccurrences(of: "</", with: "<\\/") + "]")
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static let slideshowTemplate = #"""
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<title>{{TITLE}}</title>
<style>
:root { color-scheme: light dark; --bg: #f4f4f6; --bar: rgba(255,255,255,.92); --fg: #1d1d1f; --dim: #6e6e73; --line: rgba(0,0,0,.1); --accent: #0a64d6; --chip: rgba(0,0,0,.06); }
@media (prefers-color-scheme: dark) { :root { --bg: #161618; --bar: rgba(30,30,32,.92); --fg: #f2f2f4; --dim: #9a9aa0; --line: rgba(255,255,255,.12); --accent: #4c9bff; --chip: rgba(255,255,255,.08); } }
* { box-sizing: border-box; }
html, body { margin: 0; height: 100%; background: var(--bg); color: var(--fg); font: 14px -apple-system, system-ui, Roboto, sans-serif; overflow: hidden; }
body { display: flex; flex-direction: column; }
header, footer { background: var(--bar); border-color: var(--line); border-style: solid; border-width: 0; padding: 8px 10px; }
header { border-bottom-width: 1px; display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
footer { border-top-width: 1px; display: flex; flex-wrap: wrap; gap: 6px; }
#name { font-weight: 600; flex: 1 1 160px; min-width: 0; }
#count { color: var(--dim); font-size: 12px; }
.tools { display: flex; flex-wrap: wrap; gap: 4px; }
button { font: inherit; border: 1px solid var(--line); background: var(--chip); color: var(--fg); border-radius: 8px; padding: 5px 10px; cursor: pointer; }
button:disabled { opacity: .35; cursor: default; }
footer button.on { background: var(--accent); color: #fff; border-color: transparent; }
#stage { position: relative; flex: 1; overflow: hidden; touch-action: none; cursor: grab; }
#stage.dragging { cursor: grabbing; }
#canvas { position: absolute; left: 0; top: 0; transform-origin: 0 0; transition: opacity .2s ease; }
#canvas.fading { opacity: 0; }
#canvas img { display: block; max-width: none; user-select: none; -webkit-user-drag: none; }
#canvas iframe { display: block; border: 0; background: #fff; }
#zoom { color: var(--dim); font-size: 12px; min-width: 44px; text-align: center; align-self: center; }
.missing { padding: 24px; color: var(--dim); max-width: 420px; }
</style></head>
<body>
<header>
  <span id="name"></span><span id="count"></span>
  <div class="tools">
    <button id="prev" title="Previous (←)">‹</button><button id="next" title="Next (→)">›</button>
    <button id="out" title="Zoom out (−)">−</button><span id="zoom">100%</span><button id="in" title="Zoom in (+)">+</button>
    <button id="fit" title="Fit (0)">Fit</button>
  </div>
</header>
<div id="stage"><div id="canvas"></div></div>
<footer id="chips"></footer>
<script>
(function () {
  var slides = {{SLIDES}};
  var stage = document.getElementById('stage'), canvas = document.getElementById('canvas');
  var label = document.getElementById('zoom'), chips = document.getElementById('chips');
  var index = 0, s = 1, x = 0, y = 0, fitScale = 1, MIN = 0.05, MAX = 10;
  function clamp(v) { return Math.max(MIN, Math.min(MAX, v)); }
  function apply() { canvas.style.transform = 'translate(' + x + 'px,' + y + 'px) scale(' + s + ')'; label.textContent = Math.round(s * 100) + '%'; }
  function size() { return { w: canvas.offsetWidth || 1, h: canvas.offsetHeight || 1 }; }
  function fit() {
    var r = stage.getBoundingClientRect(), n = size();
    s = fitScale = clamp(Math.min(r.width / n.w, r.height / n.h) * 0.96);
    x = (r.width - n.w * s) / 2; y = (r.height - n.h * s) / 2; apply();
  }
  function zoomAt(f, cx, cy) { var to = clamp(s * f); x = cx - (cx - x) * to / s; y = cy - (cy - y) * to / s; s = to; apply(); }
  function centre() { var r = stage.getBoundingClientRect(); return [r.width / 2, r.height / 2]; }
  function show(i) {
    if (!slides.length) { document.getElementById('name').textContent = 'No previews'; return; }
    index = (i + slides.length) % slides.length;
    var sl = slides[index];
    document.getElementById('name').textContent = sl.title;
    document.getElementById('count').textContent = (index + 1) + ' of ' + slides.length;
    document.getElementById('prev').disabled = document.getElementById('next').disabled = slides.length < 2;
    Array.prototype.forEach.call(chips.children, function (c, k) { c.className = k === index ? 'on' : ''; });
    canvas.classList.add('fading');
    setTimeout(function () {
      canvas.innerHTML = '';
      if (!sl.src) {
        var m = document.createElement('div'); m.className = 'missing'; m.textContent = sl.missing || 'This preview could not be found.';
        canvas.appendChild(m); fit(); canvas.classList.remove('fading'); return;
      }
      if (sl.kind === 'page') {
        var r = stage.getBoundingClientRect(), f = document.createElement('iframe');
        f.src = sl.src; f.style.width = Math.max(320, r.width) + 'px'; f.style.height = Math.max(320, r.height) + 'px';
        canvas.appendChild(f); s = fitScale = 1; x = 0; y = 0; apply(); canvas.classList.remove('fading');
      } else {
        var img = new Image();
        img.onload = function () { fit(); canvas.classList.remove('fading'); };
        img.onerror = function () { canvas.textContent = 'This image could not be loaded.'; fit(); canvas.classList.remove('fading'); };
        img.alt = sl.title; img.src = sl.src; canvas.appendChild(img);
      }
    }, 120);
  }
  slides.forEach(function (sl, k) {
    var b = document.createElement('button'); b.textContent = sl.title; b.onclick = function () { show(k); }; chips.appendChild(b);
  });
  if (slides.length < 2) chips.style.display = 'none';
  document.getElementById('prev').onclick = function () { show(index - 1); };
  document.getElementById('next').onclick = function () { show(index + 1); };
  document.getElementById('in').onclick = function () { var c = centre(); zoomAt(1.4, c[0], c[1]); };
  document.getElementById('out').onclick = function () { var c = centre(); zoomAt(1 / 1.4, c[0], c[1]); };
  document.getElementById('fit').onclick = fit;
  window.addEventListener('resize', function () { if (slides[index] && slides[index].kind !== 'page') fit(); });
  stage.addEventListener('wheel', function (e) {
    e.preventDefault();
    var r = stage.getBoundingClientRect(), cx = e.clientX - r.left, cy = e.clientY - r.top;
    var mouse = e.deltaMode !== 0 || (e.deltaX === 0 && Number.isInteger(e.deltaY) && Math.abs(e.deltaY) >= 40);
    if (e.ctrlKey || mouse) zoomAt(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0025)), cx, cy);
    else { x -= e.deltaX; y -= e.deltaY; apply(); }
  }, { passive: false });
  var last = 1;
  stage.addEventListener('gesturestart', function (e) { e.preventDefault(); last = 1; });
  stage.addEventListener('gesturechange', function (e) { e.preventDefault(); var r = stage.getBoundingClientRect(); zoomAt(e.scale / last, e.clientX - r.left, e.clientY - r.top); last = e.scale; });
  var pointers = {}, pinch = null, pan = null, start = null;
  function points() { return Object.keys(pointers).map(function (k) { return pointers[k]; }); }
  stage.addEventListener('pointerdown', function (e) {
    stage.setPointerCapture(e.pointerId); pointers[e.pointerId] = { x: e.clientX, y: e.clientY };
    var p = points();
    if (p.length === 1) { pan = { x: e.clientX - x, y: e.clientY - y }; start = { x: e.clientX, y: e.clientY }; stage.classList.add('dragging'); }
    if (p.length === 2) { pan = null; start = null; pinch = { d: Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y) }; }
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
    var p0 = pointers[e.pointerId];
    if (start && p0 && s <= fitScale * 1.05) {
      var dx = p0.x - start.x, dy = p0.y - start.y;
      if (Math.abs(dx) > 60 && Math.abs(dy) < 50) { delete pointers[e.pointerId]; start = null; pan = null; stage.classList.remove('dragging'); show(index + (dx < 0 ? 1 : -1)); return; }
    }
    delete pointers[e.pointerId]; pinch = null; start = null; stage.classList.remove('dragging');
    var p = points(); pan = p.length === 1 ? { x: p[0].x - x, y: p[0].y - y } : null;
  }
  stage.addEventListener('pointerup', up); stage.addEventListener('pointercancel', up);
  stage.addEventListener('dblclick', function (e) { var r = stage.getBoundingClientRect(); if (s > fitScale * 1.05) fit(); else zoomAt(2, e.clientX - r.left, e.clientY - r.top); });
  document.addEventListener('keydown', function (e) {
    var c = centre();
    if (e.key === 'ArrowRight') show(index + 1);
    else if (e.key === 'ArrowLeft') show(index - 1);
    else if (e.key === '+' || e.key === '=') zoomAt(1.4, c[0], c[1]);
    else if (e.key === '-') zoomAt(1 / 1.4, c[0], c[1]);
    else if (e.key === '0') fit();
  });
  var start0 = parseInt((location.hash || '').replace('#', ''), 10);
  show(isNaN(start0) ? 0 : start0);
})();
</script>
</body></html>
"""#
}
