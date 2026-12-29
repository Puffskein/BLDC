"""Draw selected digital traces from an Icarus 1 ps VCD. Standard library only.

render(vcd, svg, title, subtitle, start_ps, end_ps, rows, markers)
    rows = [('valid', '配置有效', 'bin'), ('data', '配置值', 'hex')]
    markers = [(315000, '接收配置'), (325000, '开始计算')]
    Use unique leaf names or full dot-separated paths. All arguments denoting
    times are in ps. The drawing shows absolute ns, without resampling.
"""
from html import escape
from math import ceil, log10
from pathlib import Path
from unicodedata import east_asian_width


def read_vcd(vcd, names):
    """Return {name: (width, [(time_ps, zero_extended_bits), ...])}."""
    names = set(names)
    refs, widths, changes = {}, {}, {}
    scope = []
    now = 0
    with Path(vcd).open(encoding="utf-8-sig") as src:
        scale = None
        for raw in src:
            tokens = raw.split()
            if not tokens:
                continue
            kind = tokens[0]
            if kind == "$timescale":
                while "$end" not in tokens:
                    tokens.extend(next(src).split())
                scale = "".join(tokens[1:tokens.index("$end")]).lower()
            elif kind == "$scope":
                scope.append(tokens[2])
            elif kind == "$upscope":
                scope.pop()
            elif kind == "$var":
                width, code, leaf = int(tokens[2]), tokens[3], tokens[4]
                for key in names.intersection((leaf, ".".join(scope + [leaf]))):
                    if key in refs and refs[key] != code:
                        raise ValueError(f"VCD 中存在多个 {key}，请使用带层级的信号名")
                    refs[key] = code
                    widths[code] = width
                    changes.setdefault(code, [])
            elif kind == "$enddefinitions":
                break
        if scale != "1ps":
            raise ValueError(f"需要 1 ps 的 VCD，读到 {scale!r}")
        if names - refs.keys():
            raise ValueError("未找到信号 " + ", ".join(sorted(names - refs.keys())))

        for raw in src:
            line = raw.strip()
            if not line:
                continue
            if line[0] == "#":
                now = int(line[1:])
                continue
            if line[0] in "01xXzZ":
                value, code = line[0], line[1:]
            elif line[0] in "bB":
                value, code = line[1:].split()
            else:
                continue
            if code not in changes:
                continue
            value = value.lower()
            fill = value[0] if value[0] in "xz" else "0"
            value = value.rjust(widths[code], fill)
            events = changes[code]
            # A VCD has no sub-tick order. Keep the final value at each tick.
            if events and events[-1][0] == now:
                events.pop()
            if not events or events[-1][1] != value:
                events.append((now, value))
    return {key: (widths[code], changes[code]) for key, code in refs.items()}


def _segments(trace, start, end):
    width, changes = trace
    prev, val = start, "x" * width
    for t, bits in changes:
        if t >= end:
            break
        if t > start:
            yield prev, t, val
            prev = t
        val = bits
    yield prev, end, val


def _value(bits, fmt):
    if fmt == "bin" or "x" in bits or "z" in bits:
        return bits.upper()
    if fmt == "hex":
        return "0x" + format(int(bits, 2), f"0{(len(bits)+3)//4}X")
    return str(int(bits, 2))


def _ns(ps):
    return f"{ps / 1000:.3f}".rstrip("0").rstrip(".")


def _text_width(s, size):
    return ceil(size * sum(1.06 if east_asian_width(c) in "WF" else
                           .96 if c in "MW@%" else .67 for c in s))


def render(vcd, svg, title, subtitle, start_ps, end_ps, rows, markers=()):
    """Write an SVG to the supplied path or open text stream."""
    rows, markers = list(rows), sorted(markers, key=lambda m: m[0])
    span = end_ps - start_ps
    if span <= 0 or not rows:
        raise ValueError("请选择有效的时间范围和至少一条信号")
    if any(fmt not in ("hex", "bin", "dec") for _, _, fmt in rows):
        raise ValueError("显示格式可选 hex、bin、dec")
    if any(not start_ps <= t <= end_ps for t, _ in markers):
        raise ValueError("事件标记超出了显示时间范围")
    traces = read_vcd(vcd, [name for name, _, _ in rows])
    paths = [name if traces[name][0] == 1 else f"{name}  ·  {fmt}"
             for name, _, fmt in rows]
    left = max(240, max(_text_width(s, 14) for s in paths) + 62,
               max(_text_width(s, 17) for _, s, _ in rows) + 62)
    tags = [max(122, _text_width(label, 16) + 30, _text_width(_ns(t)+" ns", 14) + 30)
            for t, label in markers]
    margin = max(58, _text_width(_ns(end_ps), 14) // 2 + 26)
    width = max(left + 1122 + margin, _text_width(title, 28) + 104,
                _text_width(subtitle, 17) + 104, left + sum(tags) + 14 * len(tags) + margin)
    right = width - margin
    plot = right - left
    top, pitch = (206 if markers else 122), 58
    bottom = top + pitch * len(rows)
    height = bottom + 96
    navy, muted = "#173452", "#4c657e"
    accents = ("#ac421c", "#126c63", "#3156a0", "#764a9e", "#955310")
    mono = "Consolas, DejaVu Sans Mono, monospace"
    parts = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
             f'viewBox="0 0 {width} {height}" lang="zh-CN" '
             'font-family="Microsoft YaHei, PingFang SC, Noto Sans CJK SC, sans-serif">',
             f'<title>{escape(title)}</title><desc>{escape(subtitle)}</desc>']
    add = parts.append

    def x(t):
        return left + (t - start_ps) * plot / span

    def text(px, py, s, size=15, color=navy, bold=False, anchor="start", code=False):
        font = f' font-family="{mono}"' if code else ""
        add(f'<text x="{px:g}" y="{py}" text-anchor="{anchor}" fill="{color}" '
            f'font-size="{size}" font-weight="{600 if bold else 400}"{font}>{escape(s)}</text>')

    def line(x1, y1, x2, y2, color, w=1, dash=""):
        pattern = f' stroke-dasharray="{dash}"' if dash else ""
        add(f'<path d="M{x1:.4f} {y1} L{x2:.4f} {y2}" stroke="{color}" '
            f'stroke-width="{w}"{pattern}/>')

    add(f'<rect width="{width}" height="{height}" fill="#ffffff"/>')
    add(f'<rect width="{width}" height="96" fill="{navy}"/>')
    text(34, 41, title, 28, "#ffffff", True)
    text(35, 76, subtitle, 17, "#dae9f8")
    if markers:
        text(34, 139, "关键事件", 18, navy, True)
        text(34, 165, "绝对时间 / ns", 15, muted)
    for i in range(len(rows)):
        y = top + i * pitch
        if i % 2 == 0:
            add(f'<rect x="0" y="{y}" width="{width}" height="{pitch}" fill="#f3f7fa"/>')
        line(30, y, right, y, "#dce6eb")
    # Keep ticks at integer picoseconds and use human-friendly round spacings.
    tick_width = max(92, _text_width(_ns(end_ps), 14) + 30)
    target = max(1, span * tick_width / plot)
    base = 10 ** int(log10(target))
    step = next(n * base for n in (1, 2, 5, 10) if n * base >= target)
    for t in range(((start_ps + step - 1) // step) * step, end_ps + 1, step):
        line(x(t), top, x(t), bottom, "#d3e1e9")
        line(x(t), bottom, x(t), bottom + 7, muted)
        text(x(t), bottom + 28, _ns(t), 14, muted, anchor="middle", code=True)
    line(left, top, left, bottom, "#acc2d0")
    line(30, bottom, right, bottom, "#acc2d0")
    text(34, bottom + 28, "仿真时间 / ns", 16, navy, True)

    # Move crowded captions apart without crossing their leaders. The canvas
    # has enough room for every box even when all events share a timestamp.
    starts, edge = [], left
    for (t, _), size in zip(markers, tags):
        starts.append(max(edge, x(t) - size/2))
        edge = starts[-1] + size + 14
    edge = right
    for i in reversed(range(len(starts))):
        starts[i] = min(starts[i], edge - tags[i])
        edge = starts[i] - 14
    for i, ((t, label), a, size) in enumerate(zip(markers, starts, tags)):
        mid, color = a + size/2, accents[i % len(accents)]
        line(mid, 169, x(t), top, color, 1.4)
        line(x(t), top, x(t), bottom, color, 1.35, "5 4")
        add(f'<circle cx="{x(t):.4f}" cy="{top}" r="3.6" fill="{color}"/>')
        add(f'<rect x="{a:g}" y="110" width="{size}" height="59" rx="7" '
            f'fill="{color}" fill-opacity=".07" stroke="{color}" stroke-opacity=".35"/>')
        text(mid, 133, label, 16, color, True, "middle")
        text(mid, 155, _ns(t) + " ns", 14, color, anchor="middle", code=True)

    for i, (name, label, fmt) in enumerate(rows):
        trace = traces[name]
        y = top + i * pitch + pitch // 2
        hi, lo = y - 13, y + 13
        color = "#116767" if trace[0] == 1 else "#225694"
        text(34, y - 3, label, 17, navy, True)
        text(34, y + 17, paths[i], 14, muted, code=True)
        last_y = None
        for a, b, bits in _segments(trace, start_ps, end_ps):
            xa, xb = x(a), x(b)
            raw = _value(bits, fmt)
            ink = "#a63a48" if "x" in bits or "z" in bits else color
            hint = f"{name} = {raw}  [{_ns(a)}, {_ns(b)}) ns"
            add(f'<g><title>{escape(hint)}</title>')
            if trace[0] == 1:
                level = hi if bits == "1" else lo if bits == "0" else y
                if last_y is not None:
                    line(xa, last_y, xa, level, ink, 2.2)
                line(xa, level, xb, level, ink, 2.2, "4 3" if level == y else "")
                if level == y and xb - xa > 32:
                    text((xa+xb)/2, y-6, raw, 14, ink, True, "middle", True)
                last_y = level
            else:
                # Sloping ends meet exactly at the data change, even for a
                # bus value held for a fraction of a pixel.
                inset = min(5, (xb-xa)/3)
                l = xa if a == start_ps else xa + inset
                r = xb if b == end_ps else xb - inset
                add(f'<path d="M{xa:.4f} {y} L{l:.4f} {hi} H{r:.4f} L{xb:.4f} {y} '
                    f'L{r:.4f} {lo} H{l:.4f} Z" stroke="{ink}" stroke-width="1.6" '
                    f'fill="{ink}" fill-opacity=".08"/>')
                label_width = _text_width(raw, 15) + 10
                if r - l >= label_width:
                    # Keep a vertical event guide from crossing the digits.
                    mid = (l+r)/2
                    if any(abs(x(t)-mid) < label_width/2 for t, _ in markers):
                        add(f'<rect x="{mid-label_width/2:g}" y="{y-11}" width="{label_width}" '
                            'height="22" rx="3" fill="#e8eff7"/>')
                    text(mid, y+5, raw, 15, ink, True, "middle", True)
            add("</g>")
    note = f"窗口 {_ns(start_ps)} – {_ns(end_ps)} ns    ·    VCD 时间单位 1 ps    ·    鼠标悬停可查看数值和时间区间"
    text(34, bottom + 70, note, 15, muted)
    add("</svg>")
    content = "\n".join(parts) + "\n"
    if hasattr(svg, "write"):
        svg.write(content)
    else:
        Path(svg).write_text(content, encoding="utf-8")
