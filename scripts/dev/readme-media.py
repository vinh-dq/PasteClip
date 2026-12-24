#!/usr/bin/env python3
"""Draws the animated pictures of the README into docs/media (SVG with CSS, no dependencies).

Run it again after changing a scene:  python3 scripts/dev/readme-media.py
Each scene is a loop of a few seconds. An element's states are given as (second, properties); between two
states it moves, otherwise it holds. Someone who asked for less motion sees one still frame: `still`.
Sizes and places are the app's own, in points, measured on the real views. All content is made up.
"""
import html
import os

OUT = os.path.join(os.path.dirname(__file__), "../../docs/media")
INK, SOFT, FAINT, BLUE = "#1d1b26", "#6b6779", "#a29eb0", "#3478f6"
FONT = "-apple-system,BlinkMacSystemFont,'SF Pro Text','Segoe UI','Helvetica Neue',Arial,sans-serif"


class Scene:
    def __init__(self, name, width, height, seconds, still, title, words):
        self.name, self.w, self.h, self.t, self.still = name, width, height, seconds, still
        self.title, self.words = title, words
        self.css, self.moves, self.body, self.n = [], [], [], 0

    # -- drawing
    def add(self, *parts): self.body.extend(parts)

    def animate(self, states, inner, attrs="", ease="ease-in-out"):
        """`inner` going through `states`: [(second, {"opacity": 1, "x": 0, "y": 0, "scale": 1}), …]."""
        self.n += 1
        name = f"a{self.n}"
        keys = sorted({k for _, s in states for k in s})
        filled, last = [], {k: next(s[k] for _, s in states if k in s) for k in keys}
        for second, state in states:
            last = {**last, **state}
            filled.append((second, dict(last)))

        def css(state):
            out = []
            if "opacity" in state: out.append(f"opacity:{state['opacity']:g}")
            if {"x", "y"} & set(state) or "scale" in state:
                move = f"translate({state.get('x', 0):g}px,{state.get('y', 0):g}px)"
                out.append("transform:" + move + (f" scale({state['scale']:g})" if "scale" in state else ""))
            for k in ("stroke-dashoffset", "width"):
                if k in state: out.append(f"{k}:{state[k]:g}" + ("px" if k == "width" else ""))
            return ";".join(out)

        def at(second):
            before = [f for f in filled if f[0] <= second] or [filled[0]]
            return before[-1][1]

        steps = [(0, filled[0][1])] + filled + [(self.t, filled[-1][1])]
        frames = " ".join(f"{100 * s / self.t:.2f}%{{{css(p)}}}" for s, p in steps)
        self.css.append(f"#{name}{{{css(at(self.still))}}}")
        self.moves.append(f"@keyframes {name}{{{frames}}} #{name}{{animation:{name} {self.t}s {ease} infinite}}")
        return f'<g id="{name}" {attrs}>{inner}</g>'

    def show(self, start, end, inner, fade=0.2, rise=0):
        """Seen from `start` to `end`, fading in place as the app's windows do."""
        states = [(max(0, start), {"opacity": 0, "y": rise}), (start + fade, {"opacity": 1, "y": 0}),
                  (end, {"opacity": 1}), (min(self.t, end + fade), {"opacity": 0})]
        if start <= 0: states = [(0, {"opacity": 1, "y": 0})] + states[2:]
        if end >= self.t: states = states[:-1]
        if not rise: states = [(s, {k: v for k, v in p.items() if k != "y"}) for s, p in states]
        return self.animate(states, inner)

    def typed(self, start, end, x, y, words, size=12, fill=INK, weight=400, until=None, width=None):
        """Words that appear as they're typed."""
        self.n += 1
        clip, wide = f"c{self.n}", width or len(words) * size * 0.56
        steps = max(1, len(words))
        rect = f'<rect id="{clip}r" x="{x - 1}" y="{y - size - 2}" height="{size + 8}" width="{wide + 4}"/>'
        a, b = 100 * start / self.t, 100 * end / self.t
        self.css.append(f"#{clip}r{{transform-origin:{x - 1}px 0}}")
        self.moves.append(f"@keyframes {clip}{{0%,{a:.2f}%{{transform:scaleX(0);animation-timing-function:steps({steps})}}{b:.2f}%,100%{{transform:scaleX(1)}}}}"
                          f"#{clip}r{{animation:{clip} {self.t}s linear infinite}}")
        out = f'<clipPath id="{clip}">{rect}</clipPath><g clip-path="url(#{clip})">{text(x, y, words, size, fill, weight)}</g>'
        return self.show(start, until, out, 0.12) if until else out

    def keys(self, start, keys, words, end=None):
        """The keys being pressed, at the top of the picture."""
        end = end or start + 1.5
        caps, x = "", 12
        for key in keys:
            wide = max(24, 13 + 8.2 * len(key))
            caps += f'<rect x="{x}" y="7" width="{wide}" height="22" rx="6" fill="#fff" fill-opacity=".16" stroke="#fff" stroke-opacity=".35"/>' + text(x + wide / 2, 22.5, key, 12.5, "#fff", 600, "middle")
            x += wide + 5
        caps += text(x + 4, 22.5, words, 12, "#fff", 500)
        total = x + 4 + len(words) * 6.2 + 12
        self.add(self.show(start, end, f'<g transform="translate({(self.w - total) / 2:.1f} 12)"><rect width="{total:.1f}" height="36" rx="12" fill="#1c1830" fill-opacity=".86"/>{caps}</g>', 0.15))

    def pointer(self, states):
        arrow = '<path d="M0 0v17l4.6-4 3.2 7.4 3-1.3-3.2-7.2 6.2-.4z" fill="#111" stroke="#fff" stroke-width="1.2" stroke-linejoin="round"/>'
        self.add(self.animate(states, arrow))

    def write(self):
        svg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.w} {self.h}" width="{self.w}" height="{self.h}" role="img" aria-labelledby="t d">
<title id="t">{html.escape(self.title)}</title><desc id="d">{html.escape(self.words)}</desc>
<style>text{{font-family:{FONT}}}{"".join(self.css)}@media (prefers-reduced-motion:no-preference){{{"".join(self.moves)}}}</style>
<defs>
<linearGradient id="wall" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#bfb0f0"/><stop offset=".55" stop-color="#d5b7e6"/><stop offset="1" stop-color="#efbfd8"/></linearGradient>
<linearGradient id="ai" x1="0" y1="0" x2="1" y2=".25"><stop offset="0" stop-color="#3f8cff"/><stop offset=".38" stop-color="#8a63f6"/><stop offset=".72" stop-color="#e65fb4"/><stop offset="1" stop-color="#ff9a7b"/></linearGradient>
<linearGradient id="rim" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".95"/><stop offset=".6" stop-color="#fff" stop-opacity=".25"/><stop offset="1" stop-color="#7a5fa8" stop-opacity=".28"/></linearGradient>
<linearGradient id="sale" x1="0" y1="1" x2="1" y2="0"><stop offset="0" stop-color="#24528f"/><stop offset=".5" stop-color="#7c7079"/><stop offset="1" stop-color="#f0955f"/></linearGradient>
<filter id="soft" x="-20%" y="-20%" width="140%" height="150%"><feDropShadow dx="0" dy="9" stdDeviation="10" flood-color="#2d1f5c" flood-opacity=".24"/></filter>
<filter id="low" x="-20%" y="-20%" width="140%" height="150%"><feDropShadow dx="0" dy="2" stdDeviation="3" flood-color="#2d1f5c" flood-opacity=".16"/></filter>
<filter id="glow" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="6"/></filter>
<clipPath id="stage"><rect width="{self.w}" height="{self.h}" rx="14"/></clipPath>
</defs>
<g clip-path="url(#stage)"><rect width="{self.w}" height="{self.h}" fill="url(#wall)"/>
{chr(10).join(self.body)}
</g></svg>
'''
        with open(os.path.join(OUT, self.name + ".svg"), "w") as file: file.write(svg)
        print(self.name, len(svg) // 1024, "KB")


# -- pieces ------------------------------------------------------------------------------------------------

def text(x, y, words, size=12, fill=INK, weight=400, anchor="start", extra=""):
    return f'<text x="{x:g}" y="{y:g}" font-size="{size:g}" fill="{fill}" font-weight="{weight}" text-anchor="{anchor}" {extra}>{html.escape(words)}</text>'

def box(x, y, w, h, r=8, fill="#fff", extra=""): return f'<rect x="{x:g}" y="{y:g}" width="{w:g}" height="{h:g}" rx="{r:g}" fill="{fill}" {extra}/>'

def shade(x, y, w, h, r, much=.08): return box(x, y, w, h, r, INK, f'fill-opacity="{much}"')

def rim(x, y, w, h, r): return box(x + .5, y + .5, w - 1, h - 1, r, "none", 'stroke="url(#rim)"')

def glass(x, y, w, h, r=20):
    """See-through, as the shelf, the timers and the small bars."""
    return f'<g filter="url(#soft)">{box(x, y, w, h, r, "#f1e4fb", 'fill-opacity=".86"')}</g>' + rim(x, y, w, h, r)

def paper(x, y, w, h, r=24):
    """Glass for reading, nearly solid: chats and translations."""
    return f'<g filter="url(#soft)">{box(x, y, w, h, r, "#ece9ef")}</g>' + rim(x, y, w, h, r)

def window(x, y, w, h, title=""):
    dots = "".join(f'<circle cx="{x + 15 + i * 13}" cy="{y + 14}" r="4" fill="{c}"/>' for i, c in enumerate(("#ec5f57", "#f4bf4f", "#61c554")))
    return f'<g filter="url(#soft)">{box(x, y, w, h, 11)}</g>{dots}' + text(x + 62, y + 18, title, 11, FAINT, 600) + f'<path d="M{x} {y + 28}h{w}" stroke="{INK}" stroke-opacity=".08"/>'

ICONS = {
    "close": "M4 4l8 8M12 4l-8 8", "plus": "M8 3v10M3 8h10", "minus": "M4 8h8", "up": "M8 13V3.500M4 7l4-4 4 4", "check": "M3.500 8.500l3 3 6-7", "down": "M4.500 6.500l3.500 3.500 3.500-3.500",
    "swap": "M2 5.500h11M10.500 3l2.500 2.500M14 10.500H3M5.500 13L3 10.500", "pin": "M5.500 2h5l-.8 5 2 2H4.300l2-2zM8 9v5", "copy": "M5.500 2.500h5l2.500 2.500v6h-7.500zM5.500 5H3v8.500h6.500V11",
    "again": "M13 8a5 5 0 1 1-1.500-3.500M12 1.800v3H9", "pencil": "M3 13l.7-3L11 2.700 13.300 5 6 12.300z", "search": "M7 2.500a4.500 4.500 0 1 0 0 9a4.500 4.500 0 1 0 0-9M10.500 10.500L14 14",
    "new": "M13 8.500V13H3V3h4.500M7 9l.5-2 5-5L14 3.500l-5 5z", "pip": "M2 3h9v6H2zM7 7.500h7V13H7z", "bubble": "M2.500 3h11v8H8l-2.500 2.500V11h-3zM6 9l2-5 2 5M6.700 7.500h2.600", "nib": "M8 2L5 9.500V14M8 2l3 7.500V14M5 9.500h6",
    "lines": "M2 4h12M2 8h9M2 12h12", "picture": "M2 3h12v10H2zM4 11l3-3.500 2 2 2-2.500 2 4", "link": "M7 9a2.500 2.500 0 0 0 3.500 0l2-2A2.500 2.500 0 0 0 9 3.500M9 7a2.500 2.500 0 0 0-3.500 0l-2 2A2.500 2.500 0 0 0 7 12.500",
    "clock": "M8 2.500a5.500 5.500 0 1 0 0 11a5.500 5.500 0 1 0 0-11M8 5v3.200l2 1.300", "timer": "M8 3a5.500 5.500 0 1 1-4 1.600M8 8.500L5.500 5.500", "stack": "M8 2l6 3-6 3-6-3zM2 8l6 3 6-3M2 11l6 3 6-3", "lock": "M4 7.500h8V13H4zM6 7.500V5a2.300 2.300 0 0 1 4.400-1",
    "rect": "M2 4h12v8.500H2z", "oval": "M8 2.500a5.500 5.500 0 1 0 0 11a5.500 5.500 0 1 0 0-11", "line": "M3 13L13 3", "arrow": "M3 13L13 3M6.500 3H13v6.500", "pen": "M2 10c2-5 5-7 5-4s-3 6-1 6 3-4 5-4 0 3 3 3", "marker": "M3 13h4l6-7-3-3-7 7z",
    "crop": "M4.500 1.500v10h10M1.500 4.500h10v10", "undo": "M5.500 3L2.500 6l3 3M2.500 6H10a3.300 3.300 0 0 1 0 6.600H7", "redo": "M10.500 3l3 3-3 3M13.500 6H6a3.300 3.300 0 0 0 0 6.600h3", "moon": "M12.500 10A5.500 5.500 0 1 1 7 3a4.500 4.500 0 0 0 5.500 7z",
}

def icon(name, x, y, size=14, colour=INK, wide=None):
    """Centred on x, y; thinner when small."""
    wide = min(wide or 9, max(.8, size * .1)) if size < 13 else wide or 1.5
    return f'<path d="{ICONS[name]}" transform="translate({x - size / 2:g} {y - size / 2:g}) scale({size / 16:g})" fill="none" stroke="{colour}" stroke-width="{wide * 16 / size:.2f}" stroke-linecap="round" stroke-linejoin="round"/>'

def star(x, y, size=14):
    one = lambda cx, cy, r: f'<path d="M{cx} {cy - r}q{r * .16:g} {r * .84:g} {r} {r}q{-r * .84:g} {r * .16:g} {-r} {r}q{-r * .16:g} {-r * .84:g} {-r} {-r}q{r * .84:g} {-r * .16:g} {r} {-r}z" fill="#8a63f6"/>'
    return f'<g transform="translate({x - size / 2:g} {y - size / 2:g}) scale({size / 16:g})">{one(9.5, 9.5, 6)}{one(3.6, 5, 2.8)}{one(8, 2, 1.8)}</g>'

def white(x, y, w, h=24):
    """The light capsule buttons on glass have."""
    return f'<g filter="url(#low)">{box(x, y, w, h, h / 2, "#f8f2fc")}</g>'

def blue(x, y, w, h, words, key=""):
    return box(x, y, w, h, h / 2, BLUE) + text(x + 13, y + h / 2 + 4.500, words, 13, "#fff", 650) + (text(x + w - 12, y + h / 2 + 4, key, 11, "#fff", 500, "end", 'fill-opacity=".7"') if key else "")

def outlined(x, y, words, w, h=28): return box(x, y, w, h, h / 2, "none", f'stroke="{INK}" stroke-opacity=".17"') + text(x + w / 2, y + h / 2 + 4.300, words, 12, INK, 600, "middle")

def field(x, y, w, h, r=None): return box(x, y, w, h, r or h / 2, "#dedbe3", 'stroke="url(#ai)" stroke-width="1.600"')

def poster(x, y, s=1):
    return (f'<g transform="translate({x} {y}) scale({s})">' + box(0, 0, 240, 150, 6, "url(#sale)") + '<circle cx="196" cy="52" r="26" fill="#f4d262"/>'
            + text(16, 36, "SUMMER SALE", 19, "#fff", 800) + text(16, 54, "Everything for long, bright days", 9, "#fff", 500) + text(16, 78, "Up to 40% off", 14, "#ffe27a", 700) + text(16, 132, "Ends Sunday, 8 PM", 8.5, "#fff", 600) + "</g>")

def sales(x, y, s=1):
    """A picture of a small chart, to ask about."""
    out = box(0, 0, 150, 98, 7, "#fff", f'stroke="{INK}" stroke-opacity=".1"') + text(11, 17, "Ice creams sold", 9.5, INK, 700)
    for i, (day, high, colour) in enumerate((("Mon", 26, "#9db8f5"), ("Tue", 34, "#9db8f5"), ("Wed", 14, "#f3917a"), ("Thu", 40, "#9db8f5"), ("Fri", 52, "#9db8f5"))):
        out += box(14 + i * 26, 82 - high, 16, high, 3, colour) + text(22 + i * 26, 92, day, 7, SOFT, 500, "middle")
    return f'<g transform="translate({x} {y}) scale({s})">{out}</g>'

CARD_W, CARD_H = 124, 133

def card(kind, x, y, tools=False):
    """A card of the shelf at 0.565 of its size."""
    app, colour, mark = {"text": ("Notes", "#f2b63c", "lines"), "hello": ("Mail", "#2d8cf0", "lines"), "image": ("Screenshot", "#4a90e2", "picture"), "link": ("Safari", "#2d8cf0", "link"), "colour": ("Design", "#e2574c", "oval")}[kind]
    on = kind == "colour"
    out = f'<g filter="url(#low)">{box(0, 0, CARD_W, CARD_H, 11.500, "#5b6cff" if on else "#fff")}</g>'
    if kind == "image": out += box(0, 0, CARD_W, CARD_H, 11.500, "#eceaf2") + sales(8, 32, .72)
    out += box(7, 6, 25 + len(app) * 5.300, 16, 8, "#fff" if on else INK, f'fill-opacity="{.3 if on else .07}"') + f'<circle cx="15" cy="14" r="5" fill="{colour}"/>' + text(24, 17.500, app, 9, "#fff" if on else SOFT, 600)
    out += icon(mark, CARD_W - 14, 14, 9, "#fff" if on else FAINT, 1)
    lines = {"text": ["Picnic list", "1. Bread and cheese", "2. Lemonade", "3. A blanket"], "hello": ["See you at the", "lake on Sunday,", "around ten!"], "link": ["Lake weather", "weather.example"]}.get(kind, [])
    for i, line in enumerate(lines): out += text(10, 39 + i * 14, line, 10, SOFT if kind == "link" and i else INK, 600 if kind == "link" and not i else 400)
    if on: out += text(10, 112, "#5B6CFF", 13, "#fff", 700)
    elif kind != "image": out += text(10, CARD_H - 10, {"text": "54 characters", "hello": "41 characters", "link": ""}[kind], 8, FAINT, 500)
    if tools:
        out += f'<g filter="url(#low)"><circle cx="{CARD_W - 33}" cy="{CARD_H - 14}" r="8.500" fill="#fff"/><circle cx="{CARD_W - 14}" cy="{CARD_H - 14}" r="8.500" fill="#fff" stroke="url(#ai)"/></g>' + icon("bubble", CARD_W - 33, CARD_H - 14, 9.500, SOFT, 1) + star(CARD_W - 14, CARD_H - 14, 9)
    return f'<g transform="translate({x} {y})">{out}</g>'

def shelf_bar(x, y):
    out = box(x, y, 112, 23, 11.500, "#fff", 'fill-opacity=".72" stroke="url(#ai)" stroke-width="1.400"') + star(x + 15, y + 11.500, 11) + text(x + 25, y + 15.500, "Ask AI", 10.500, INK, 650)
    out += box(x + 68, y + 5.500, 36, 12, 3, "none", f'stroke="{SOFT}" stroke-opacity=".5" stroke-width=".7"') + text(x + 86, y + 14.500, "⌥Space", 7.500, SOFT, 500, "middle")
    out += box(x + 118, y, 86, 23, 11.500, "#fff", 'fill-opacity=".72"') + icon("picture", x + 132, y + 11.500, 11) + text(x + 142, y + 15.500, "Images", 10.500, INK, 650) + text(x + 186, y + 15, "⌘I", 7.500, SOFT, 500)
    out += box(x + 210, y, 136, 23, 11.500, "#fff", 'fill-opacity=".5"') + icon("search", x + 224, y + 11.500, 10, SOFT, 1.200)
    out += box(x + 352, y, 74, 23, 11.500, BLUE) + icon("clock", x + 366, y + 11.500, 10.500, "#fff", 1.300) + text(x + 376, y + 15.500, "History", 10.500, "#fff", 650)
    for at, name, colour in ((438, "Work", "#eb4242"), (488, "Family", "#f28030"), (544, "Ideas", "#e0a822")): out += f'<circle cx="{x + at}" cy="{y + 11.500}" r="3.500" fill="{colour}"/>' + text(x + at + 8, y + 15.500, name, 10.500, INK, 500)
    for i, mark in enumerate(("plus", "moon")): out += f'<circle cx="{x + 660 + i * 27}" cy="{y + 11.500}" r="10.500" fill="#fff" fill-opacity=".55"/>' + icon(mark, x + 660 + i * 27, y + 11.500, 10, SOFT, 1.200)
    return out

def ring(x=0, y=0): return box(x - 2.500, y - 2.500, CARD_W + 5, CARD_H + 5, 14, "none", f'stroke="{BLUE}" stroke-width="2.200"')

def area(s, x, y, w, h, start, end, dark=.36):
    """Dragging over a part of the screen: all of it is dimmed, less where it was dragged over."""
    s.add(s.show(start - .4, end, box(0, 0, s.w, s.h, 0, "#1c1830", f'fill-opacity="{dark}"')))
    s.add(s.show(start, end, f'<g transform="translate({x} {y})">' + s.animate([(0, {"scale": .02}), (start + .1, {"scale": .02}), (end - .4, {"scale": 1})], box(0, 0, w, h, 2, "#fff", 'fill-opacity=".16" stroke="#fff" stroke-width="2" vector-effect="non-scaling-stroke"'), 'style="transform-origin:0 0"') + "</g>"))


# -- scenes ------------------------------------------------------------------------------------------------

def shelf():
    s = Scene("shelf", 760, 420, 13, 4.4, "The shelf",
              "Control V opens the shelf over a message. The arrow keys move along the cards, Space shows a large preview, typing finds a clip, and Return pastes it into the message.")
    s.add(window(170, 58, 420, 146, "New message"), text(190, 106, "To:  Mai", 12, SOFT), text(190, 127, "Subject:  Sunday", 12, SOFT), f'<path d="M190 139h380" stroke="{INK}" stroke-opacity=".08"/>')
    s.add(s.show(0, 9.2, box(190, 150, 1.5, 15, 0, BLUE)), s.show(9.4, 12.6, text(190, 163, "See you at the lake on Sunday, around ten!", 13)))
    kinds, left, step, top = ["text", "link", "image", "hello", "colour"], 44, 139, 259
    panel = glass(12, 212, 736, 200, 22) + shelf_bar(26, 224) + text(0, 0, "TODAY", 7.5, SOFT, 600, "middle", f'letter-spacing="1" transform="translate(30 {top + 66}) rotate(-90)"')
    panel += s.show(0, 6.4, text(264, 239.5, "Search", 10.5, FAINT), .1) + s.typed(6.5, 7.4, 264, 239.5, "lake", 10.5)
    for i, kind in enumerate(kinds):
        spot = card(kind, left + i * step, top)
        if kind == "hello": spot = s.animate([(0, {"x": 0}), (7.0, {"x": 0}), (7.25, {"x": -step * 3})], card(kind, left + i * step, top))
        elif kind == "link": spot = s.animate([(0, {"x": 0}), (7.0, {"x": 0})], spot)
        else: spot = s.animate([(0, {"opacity": 1}), (6.9, {"opacity": 1}), (7.05, {"opacity": 0}), (10.4, {"opacity": 0}), (10.5, {"opacity": 1})], spot)
        panel += spot
    moves = [(0, 0), (2.2, 0), (2.35, 1), (2.9, 1), (3.05, 2), (7.0, 2), (7.05, 0)]
    tools = f'<g transform="translate(0 0)">{ring()}<g filter="url(#low)"><circle cx="{CARD_W - 33}" cy="{CARD_H - 14}" r="8.5" fill="#fff"/><circle cx="{CARD_W - 14}" cy="{CARD_H - 14}" r="8.5" fill="#fff" stroke="url(#ai)"/></g>{icon("bubble", CARD_W - 33, CARD_H - 14, 9.5, SOFT, 1)}{star(CARD_W - 14, CARD_H - 14, 9)}</g>'
    panel += s.animate([(t, {"x": left + i * step, "y": top}) for t, i in moves], tools)
    s.add(s.show(1.2, 9.0, panel))
    s.add(s.show(3.8, 5.9, paper(286, 54, 200, 152, 18) + sales(303, 66, 1.11) + text(386, 193, "Screenshot · 1200 × 784", 10, SOFT, 400, "middle")))
    s.keys(.6, ["⌃V"], "Open the shelf", 1.9); s.keys(2.1, ["→"], "Move along the cards", 3.4)
    s.keys(3.6, ["Space"], "Look closer", 5.9); s.keys(6.3, ["l a k e"], "Just type to search", 8.1); s.keys(8.6, ["↩"], "Paste it where you were", 10.6)
    s.write()

def ask_ai():
    s = Scene("ask-ai", 760, 460, 15, 10.5, "Ask AI about anything you copied",
              "With a picture chosen in the shelf, Option Space opens a chat with it attached. A question is typed, and the answer comes with a table that can be pasted.")
    left, step, top = 44, 139, 299
    s.add(s.show(0, 1.8, window(170, 70, 420, 160, "Notes") + text(190, 126, "This week at the ice cream stand", 14, INK, 650) + "".join(box(190, 144 + i * 18, w, 8, 4, "#e4e2ea") for i, w in enumerate((330, 280, 190)))))
    panel = glass(12, 252, 736, 200, 22) + shelf_bar(26, 264) + text(264, 279.5, "Search", 10.5, FAINT) + text(0, 0, "TODAY", 7.5, SOFT, 600, "middle", f'letter-spacing="1" transform="translate(30 {top + 66}) rotate(-90)"')
    for i, kind in enumerate(["image", "text", "link", "hello", "colour"]): panel += card(kind, left + i * step, top, tools=i == 0)
    s.add(s.show(0, 1.8, panel + ring(left, top)))
    # The window in its own points, 780 × 460.
    win = paper(0, 0, 780, 460, 24) + f'<path d="M200 0v460" stroke="{INK}" stroke-opacity=".09"/>'
    win += text(19, 32, "Chats", 11.5, SOFT, 650) + icon("search", 151, 28, 12, SOFT) + icon("new", 178, 28, 12, SOFT)
    win += text(19, 59, "Pinned", 10.5, FAINT, 500) + text(19, 84, "Packing list", 12.5) + icon("pin", 180, 80, 9, SOFT, 1.2)
    win += s.show(0, 5.0, text(19, 115, "Today", 10.5, FAINT, 500) + text(19, 140, "A birthday poem", 12.5), .1)
    win += s.show(5.1, 14.5, text(19, 115, "Today", 10.5, FAINT, 500) + shade(10, 121, 180, 30, 10, .09) + text(19, 140, "Which day was slow…", 12.5, INK, 650) + text(19, 172, "A birthday poem", 12.5), .1)
    win += icon("close", 228, 28, 10, SOFT, 1.6) + shade(645, 15, 88, 26, 13, .075) + text(682, 32, "Gemini", 11.5, SOFT, 600, "middle") + icon("down", 716, 28.5, 9, SOFT) + icon("pin", 753, 28, 13, SOFT)
    title = lambda words: text(247, 33, words, 14, INK, 650)
    ask = "Which day was slow, and what next?"
    start = title("New chat") + star(490, 128, 24) + text(490, 172, "Ask anything", 15.5, INK, 650, "middle") + text(490, 192, "Paste a picture or text with ⌘V, drop a file, or start from a recent clip.", 12, SOFT, 400, "middle")
    for i, (at, words, wide) in enumerate(((215, "Describe", 77), (298, "Read the text", 104), (408, "Translate", 80), (494, "Summarize", 91), (591, "Explain", 67))): start += outlined(at, 318, words, wide)
    start += field(215, 356, 386, 89, 17) + sales(226, 364, .47) + icon("plus", 234, 429, 12, SOFT) + f'<circle cx="585" cy="428" r="12" fill="{BLUE}"/>' + icon("up", 585, 428, 11, "#fff", 1.7)
    start += text(638, 433, "Copy", 13, INK, 650, "middle", 'fill-opacity=".25"') + shade(675, 412, 91, 34, 17, .1) + text(704, 433.5, "Paste", 13, "#fff", 650, "middle")
    start += s.show(0, 3.0, text(252, 433, "Ask about it, or press Return", 13, FAINT), .1) + s.typed(3.1, 4.8, 252, 433, ask, 13, width=232)
    win += s.show(0, 5.0, start, .1)
    talk = title("Which day was slow, and what next?") + sales(607, 54, 1.0) + box(520, 160, 237, 27, 13.5, BLUE) + text(638.5, 178, ask, 12.5, "#fff", 550, "middle")
    talk += field(215, 412, 386, 33) + icon("plus", 234, 428.5, 12, SOFT) + text(252, 433, "Ask a follow-up…", 13, FAINT) + f'<circle cx="585" cy="428.5" r="12" fill="{BLUE}" fill-opacity=".3"/>' + icon("up", 585, 428.5, 11, "#fff", 1.7)
    talk += text(638, 433, "Copy", 13, INK, 650, "middle") + blue(675, 411, 91, 34, "Paste", "⌘↩")
    for i, wide in enumerate((330, 270, 190)): talk += s.show(5.4, 6.8, box(223, 206 + i * 19, wide, 10, 5, "url(#ai)", 'fill-opacity=".3"'), .15)
    talk += s.show(7.0, 14.5, f'<text x="223" y="214" font-size="14" fill="{INK}"><tspan font-weight="700">Wednesday</tspan> was the slow day. For next week:</text>')
    talk += s.show(7.6, 14.5, box(223, 228, 420, 106, 10, "#fff", f'fill-opacity=".55" stroke="{INK}" stroke-opacity=".1"') + "".join(text(x, 248, w, 11.5, SOFT, 650) for x, w in ((237, "Day"), (307, "Idea"), (545, "Who"))))
    for i, row in enumerate((("Wed", "Two scoops for the price of one", "Mai"), ("Thu", "Open an hour later", "Leo"), ("Fri", "Bring a second freezer", "Mai"))):
        yy = 272 + i * 25
        talk += s.show(8.0 + i * .45, 14.5, f'<path d="M223 {yy - 16}h420" stroke="{INK}" stroke-opacity=".08"/>' + "".join(text(x, yy, w, 12.5) for x, w in zip((237, 307, 545), row)), .2)
    talk += s.show(9.6, 14.5, icon("copy", 230, 351, 13, SOFT) + icon("again", 256, 351, 13, SOFT) + outlined(215, 373, "Shorter", 70) + outlined(292, 373, "More detail", 92))
    win += s.show(5.05, 14.5, talk, .1)
    win += s.show(5.1, 6.9, box(0, 0, 780, 460, 24, "none", 'stroke="url(#ai)" stroke-width="3"'))
    s.add(s.show(1.9, 14.4, f'<g transform="translate(52 60) scale(.841)">{win}</g>'))
    s.keys(.8, ["⌥Space"], "Ask AI about the card", 2.7); s.keys(4.9, ["↩"], "Send", 6.1); s.keys(11.3, ["⌘↩"], "Paste the answer, table and all", 14.2)
    s.write()

def translate():
    s = Scene("translate-text", 760, 410, 12, 4, "Translate what you select",
              "A Japanese message is selected, Control Space shows it in English by the pointer, the 2 key changes the language to Vietnamese, and Command Return puts the translation in its place.")
    jp, en, vi = "日曜日に湖で会いましょう。", "Let's meet at the lake on Sunday.", "Hẹn gặp nhau ở hồ vào Chủ nhật nhé."
    s.add(window(80, 56, 600, 122, "Message from Kenji"))
    s.add(s.animate([(0, {"width": 0}), (.6, {"width": 0}), (1.3, {"width": 212}), (9.0, {"width": 212}), (9.1, {"width": 0})], "").replace("<g ", '<rect x="102" y="104" height="26" rx="3" fill="#b9d3ff" ').replace("></g>", "/>"))
    s.add(s.show(0, 9.0, text(104, 122, jp, 16)), s.show(9.2, 11.7, text(104, 122, vi, 16)))
    # The panel in its own points, 552 × 236.
    p = paper(0, 0, 552, 236, 24) + icon("close", 27, 28, 10, SOFT, 1.6) + text(48, 32.5, "Japanese", 12.5, SOFT, 500) + icon("swap", 122, 28, 13, SOFT)
    p += s.show(0, 5.2, shade(137, 15, 40, 26, 13, .11), .12) + s.show(5.2, 11, shade(178, 15, 38, 26, 13, .11), .12)
    for i, (x, code) in enumerate(((157, "EN"), (197, "VI"), (236, "JA"), (278, "ZH"))): p += text(x, 32.5, code, 12.5, SOFT, 600, "middle")
    p += s.show(0, 5.2, text(157, 32.5, "EN", 12.5, INK, 650, "middle"), .12) + s.show(5.2, 11, text(197, 32.5, "VI", 12.5, INK, 650, "middle"), .12)
    p += icon("pin", 525, 28, 13, SOFT) + text(22, 67, jp, 12.5, SOFT) + f'<path d="M22 82h508" stroke="{INK}" stroke-opacity=".1"/>'
    p += s.show(0, 5.2, text(22, 109, en, 16), .12) + s.show(5.3, 11, text(22, 109, vi, 16), .12)
    p += text(22, 133, "Google Translate", 11.5, SOFT) + icon("down", 121, 129.5, 8, SOFT)
    p += field(14, 150, 360, 34) + star(32, 167, 13) + text(48, 171.5, "Change it, or ask about it…", 12.5, FAINT) + text(410, 171.5, "Copy", 13, INK, 650, "middle") + blue(447, 150, 91, 34, "Paste", "⌘↩")
    for x, words, wide in ((14, "More natural", 100), (120, "Shorter", 69), (195, "More formal", 97), (298, "Explain", 67)): p += outlined(x, 194, words, wide, 27)
    s.add(s.show(2.2, 8.8, f'<g transform="translate(110 150)">{p}</g>'))
    s.pointer([(0, {"x": 102, "y": 112, "opacity": 1}), (.6, {"x": 102}), (1.3, {"x": 316, "y": 120}), (2.4, {"opacity": 1}), (2.6, {"opacity": 0})])
    s.keys(1.6, ["⌃Space"], "Translate", 3.4); s.keys(4.8, ["2"], "Another language", 6.6); s.keys(8.2, ["⌘↩"], "Put it in place", 10.4)
    s.write()

def strip(x, y, translated, clear="100%"):
    """The controls under a floating image: 454 × 30."""
    out = glass(x, y, 454, 30, 15) + icon("close", x + 19, y + 15, 9, INK, 1.7) + text(x + 28, y + 18.5, "esc", 8.5, SOFT, 600)
    for at in (52, 268, 416): out += f'<path d="M{x + at} {y + 7.5}v15" stroke="{INK}" stroke-opacity=".14"/>'
    at = x + (112 if translated else 96)
    if translated: out += icon("bubble", x + 72, y + 15, 11) + text(x + 81, y + 18.8, "EN", 10.5, INK, 600)
    out += f'<circle cx="{at + 8}" cy="{y + 15}" r="4.5" fill="none" stroke="{INK}"/><path d="M{at + 8} {y + 10.5}a4.5 4.5 0 0 0 0 9z" fill="{INK}"/>' + text(at + 16, y + 18.8, clear, 10.5, INK, 600)
    out += f'<circle cx="{at + 58}" cy="{y + 15}" r="8" fill="{INK}" fill-opacity=".08"/><circle cx="{at + 108}" cy="{y + 15}" r="8" fill="{INK}" fill-opacity=".08"/>' + icon("minus", at + 58, y + 15, 9) + icon("plus", at + 108, y + 15, 9) + text(at + 83, y + 18.8, "100%", 10.5, INK, 600, "middle")
    if translated: out += box(x + 273, y + 3, 34, 24, 12, BLUE)
    ink = "#fff" if translated else INK
    out += icon("bubble", x + 285, y + 15, 11, ink) + text(x + 294, y + 18.5, "T", 8.5, ink if translated else SOFT, 600)
    return out + star(x + 321, y + 15, 11) + text(x + 330, y + 18.5, "A", 8.5, SOFT, 600) + icon("pencil", x + 354, y + 15, 10) + text(x + 363, y + 18.5, "E", 8.5, SOFT, 600) + icon("copy", x + 386, y + 15, 11) + text(x + 395, y + 18.5, "⌘C", 8.5, SOFT, 600) + icon("lock", x + 432, y + 15, 11) + text(x + 441, y + 18.5, "L", 8.5, SOFT, 600)

def translate_image():
    s = Scene("translate-image", 760, 430, 11, 5, "Translate the text in a picture, in place",
              "Shift Command 2, then a drag over a Japanese cafe menu: its text turns into English on the same background, and pointing at a line shows the original.")
    x, y, w, h = 180, 58, 400, 300
    rows = [("抹茶ラテ", "Matcha latte", "¥580"), ("ほうじ茶", "Roasted green tea", "¥450"), ("チーズケーキ", "Cheesecake", "¥620"), ("季節のパフェ", "Seasonal parfait", "¥980")]
    s.add(f'<g filter="url(#soft)">{box(x, y, w, h, 10, "#2f4a3f")}</g>' + box(x + 10, y + 10, w - 20, h - 20, 6, "none", 'stroke="#d9c48f" stroke-opacity=".6"'))
    s.add("".join(text(x + w - 36, y + 120 + i * 43, row[2], 15, "#f3ead2", 500, "end") + f'<path d="M{x + 36} {y + 133 + i * 43}h{w - 72}" stroke="#d9c48f" stroke-opacity=".25"/>' for i, row in enumerate(rows)))
    said = lambda k, head: text(x + w / 2, y + 58, head, 24, "#f3ead2", 700, "middle") + "".join(text(x + 36, y + 120 + i * 43, r[k], 16, "#f3ead2", 500) for i, r in enumerate(rows))
    s.add(s.show(0, 3.9, said(0, "本日のメニュー"), .3), s.show(4.0, 10.6, said(1, "Today's menu"), .3))
    area(s, x, y, w, h, 1.7, 3.4)
    s.add(s.show(4.1, 10.5, strip(x - 27, y + h + 12, True)))
    tip = glass(x + 30, y + 78, 152, 45, 12) + box(x + 31, y + 79, 150, 43, 11, "#f1e4fb") + text(x + 41, y + 97, "ほうじ茶", 13, INK, 500) + text(x + 41, y + 114, "↖ Click to copy", 10.5, SOFT, 500)
    s.add(s.show(6.6, 9.4, box(x + 30, y + 144, 150, 26, 4, "#fff", 'fill-opacity=".16"') + tip))
    s.pointer([(0, {"x": x - 40, "y": y + 10}), (1.4, {"x": x, "y": y}), (1.8, {}), (3.0, {"x": x + w, "y": y + h}), (5.6, {}), (6.4, {"x": x + 120, "y": y + 156}), (9.6, {}), (10.8, {"x": x - 40, "y": y + 10})])
    s.keys(.5, ["⇧⌘2"], "Translate an area of the screen", 3.1); s.keys(6.6, ["Point"], "See the original, click to copy", 9.4)
    s.write()

def capture():
    s = Scene("screenshot", 760, 470, 14, 10.4, "Capture, mark up, ask",
              "Shift Command 1 and a drag take a screenshot. A small card offers Edit, Float, Translate and Ask AI; Edit opens the picture, where a box, an arrow and a numbered step are drawn.")
    s.add(window(100, 62, 520, 340, "Beach shop"), poster(130, 110, 1.5), "".join(box(512, 112 + i * 24, (84, 66, 76, 52)[i], 8, 4, "#e4e2ea") for i in range(4)), box(130, 354, 220, 8, 4, "#e4e2ea"))
    area(s, 124, 104, 372, 237, 1.7, 3.3)
    s.add(s.show(3.3, 3.42, box(124, 104, 372, 237, 3, "#fff", 'fill-opacity=".7"'), .12))
    x, y = 462, 254
    offer = glass(x, y, 286, 204, 18) + f'<clipPath id="thumb">{box(x + 6, y + 6, 274, 162, 12)}</clipPath><g clip-path="url(#thumb)">{shade(x + 6, y + 6, 274, 162, 0, .07)}{poster(x + 13.5, y + 6, 1.08)}</g>'
    for at, wide, mark, word in ((6, 58, "nib", "Edit"), (68, 60, "pip", "Float"), (132, 81, "bubble", "Translate"), (217, 63, "", "Ask AI")):
        offer += white(x + at, y + 174, wide) + (icon(mark, x + at + 15, y + 186, 11, INK, 1.2) if mark else star(x + at + 14, y + 186, 11)) + text(x + at + 25, y + 190, word, 11, INK, 550)
    s.add(s.show(3.7, 6.3, offer))
    # The editor in its own points, 860 × 540.
    edit = f'<g filter="url(#soft)">{box(0, 0, 860, 540, 16, "#dfd0ee")}</g>' + rim(0, 0, 860, 540, 16) + glass(103, 9, 726, 36, 18)
    for i, colour in enumerate(("#ec5f57", "#f4bf4f", "#61c554")): edit += f'<circle cx="{20 + i * 20}" cy="20" r="6" fill="{colour}"/>'
    tools = ((160, "rect", "R"), (194, "oval", "O"), (228, "line", "L"), (261, "arrow", "A"), (296, "Aa", "T"), (331, "pen", "P"), (364, "marker", "H"), (398, "blur", "B"), (432, "spot", "S"), (466, "1", "N"), (500, "crop", "C"))
    def tool(at, mark, key, on=False):
        ink = "#fff" if on else INK
        out = box(at - 16, 12, 32, 30, 9, BLUE) if on else ""
        if mark == "Aa": out += text(at, 32, "Aa", 14, ink, 500, "middle")
        elif mark == "1": out += f'<circle cx="{at}" cy="27" r="7" fill="none" stroke="{ink}" stroke-width="1.4"/>' + text(at, 31, "1", 10, ink, 650, "middle")
        elif mark == "blur": out += box(at - 8, 20, 16, 13, 2, "none", f'stroke="{ink}" stroke-width="1.4"') + "".join(box(at - 6 + (i % 4) * 3.2, 21.5 + (i // 4) * 3.4, 2.6, 2.6, 0, ink) for i in range(12) if (i + i // 4) % 2 == 0)
        elif mark == "spot": out += box(at - 8, 20.5, 16, 13, 2, "none", f'stroke="{ink}" stroke-width="1.4"') + box(at - 4.5, 24, 9, 6, 1, ink)
        else: out += icon(mark, at, 27, 15, ink)
        return out + text(at + 9, 38, key, 7, "#fff" if on else SOFT, 500)
    edit += f'<path d="M121 19v13.500l3.600-3 2.500 5.600 2.300-1-2.500-5.500h4.700z" fill="{INK}"/>' + text(136, 38, "V", 7, SOFT, 500) + "".join(tool(*t) for t in tools)
    edit += f'<path d="M524 18v18M704 18v18" stroke="{INK}" stroke-opacity=".15"/><circle cx="544" cy="27" r="10.500" fill="none" stroke="{SOFT}" stroke-width="1.500"/>' + "".join(f'<circle cx="{544 + i * 28}" cy="27" r="8" fill="{c}"/>' for i, c in enumerate(("#ee4b43", "#f29a37", "#f6cf45", "#62c466", "#3b82f6", "#1c1b20")))
    edit += shade(738, 12, 24, 30, 7, .14) + f'<circle cx="724" cy="27" r="2.500" fill="{SOFT}"/><circle cx="750" cy="27" r="4" fill="{INK}"/><circle cx="776" cy="27" r="6" fill="{SOFT}"/>' + icon("rect", 806, 27, 14, SOFT)
    edit += glass(14, 493, 124, 29, 14.5) + icon("undo", 34, 507.5, 13, SOFT) + icon("redo", 64, 507.5, 13, FAINT) + text(106, 512, "Fit", 12, INK, 600, "middle")
    edit += glass(532, 490, 314, 36, 18)
    for at, wide, word, key in ((536, 100, "Discard", "⌥esc"), (640, 74, "Copy", "⌘C"), (718, 52, "Float", "")): edit += white(at, 494, wide, 28) + text(at + 12, 512.500, word, 12, INK, 600) + text(at + wide - 11, 512, key, 9.5, SOFT, 500, "end")
    edit += box(773, 494, 69, 28, 14, BLUE) + text(785, 512.500, "Done", 12, "#fff", 600) + text(831, 512, "↩", 10, "#fff", 500, "end")
    ox, oy, k = 118, 66, 2.6
    edit += f'<g filter="url(#soft)">{poster(ox, oy, k)}</g>'
    for a, b, i in ((6.9, 8.3, 0), (8.4, 9.6, 3), (9.7, 13.6, 9)): edit += s.show(a, b, tool(*tools[i], on=True), .08)
    draw = lambda start, path, length: s.animate([(0, {"stroke-dashoffset": length}), (start, {"stroke-dashoffset": length}), (start + .8, {"stroke-dashoffset": 0})], path,
        f'fill="none" stroke="#ee4b43" stroke-width="5" stroke-linecap="round" stroke-linejoin="round" stroke-dasharray="{length}"')
    a, b = (ox + 480, oy + 322), (ox + 322, oy + 214)
    edit += draw(7.4, f'<rect x="{ox + 28}" y="{oy + 162}" width="286" height="54" rx="8"/>', 680)
    edit += draw(8.6, f'<path d="M{a[0]} {a[1]}L{b[0]} {b[1]}"/>', 192) + s.show(9.3, 13.6, f'<path d="M{b[0] + 27} {b[1] + 2}L{b[0]} {b[1]}L{b[0] + 12} {b[1] + 25}" fill="none" stroke="#ee4b43" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>', .1)
    edit += s.show(10.1, 13.6, f'<circle cx="{a[0] + 22}" cy="{a[1] + 16}" r="18" fill="#ee4b43"/>' + text(a[0] + 22, a[1] + 23, "1", 20, "#fff", 700, "middle"), .15)
    ex, ey, z = 74, 60, .72
    s.add(s.show(6.5, 13.4, f'<g transform="translate({ex} {ey}) scale({z})">{edit}</g>'))
    at = lambda px, py: {"x": ex + px * z, "y": ey + py * z}
    s.pointer([(0, {"x": 84, "y": 90}), (1.3, {"x": 124, "y": 104}), (1.8, {}), (2.9, {"x": 496, "y": 341}), (4.4, {}), (5.5, {"x": x + 34, "y": y + 184}), (6.6, {}), (7.3, at(ox + 28, oy + 162)), (8.1, at(ox + 314, oy + 216)), (8.5, at(*a)), (9.4, at(*b)), (10.0, at(a[0] + 26, a[1] + 20)), (13.2, {}), (13.9, {"x": 84, "y": 90})])
    s.keys(.4, ["⇧⌘1"], "Capture an area", 3.2); s.keys(4.2, ["E", "P", "T", "A"], "One key for each", 6.3)
    s.keys(7.0, ["R", "A", "N"], "Box, arrow, numbered step", 10.4); s.keys(11.0, ["↩"], "Done", 13.2)
    s.write()

def floating():
    s = Scene("float", 760, 430, 11, 5, "Keep an image in view",
              "Control F floats a poster above the other windows; it is made fainter to see what is behind, and a line of its text is selected and copied.")
    s.add(window(60, 58, 640, 340, "Shop page") + text(90, 116, "New banner", 18, INK, 700) + "".join(box(90, 136 + i * 24, w, 9, 4.5, "#e4e2ea") for i, w in enumerate((560, 520, 580, 430, 540, 500, 560, 380, 470, 520))))
    x, y, k = 200, 86, 1.5
    s.add(s.show(1.2, 10.4, s.animate([(0, {"opacity": 1}), (3.2, {"opacity": 1}), (4.0, {"opacity": .45}), (4.9, {"opacity": .45}), (5.7, {"opacity": 1})], f'<g filter="url(#soft)">{poster(x, y, k)}</g>')))
    s.add(s.show(1.5, 3.6, strip(x - 47, y + 235, False), .1), s.show(3.6, 5.3, strip(x - 47, y + 235, False, "45%"), .1), s.show(5.3, 10.3, strip(x - 47, y + 235, False), .1))
    s.add(s.animate([(0, {"width": 0}), (6.8, {"width": 0}), (7.6, {"width": 150}), (9.9, {"width": 150}), (10.0, {"width": 0})], "").replace("<g ", f'<rect x="{x + 22}" y="{y + 97}" height="26" rx="2" fill="#5b8def" fill-opacity=".5" ').replace("></g>", "/>"))
    s.pointer([(0, {"x": 420, "y": 230}), (5.8, {}), (6.7, {"x": x + 22, "y": y + 112}), (7.6, {"x": x + 172, "y": y + 116}), (10, {}), (10.8, {"x": 420, "y": 230})])
    s.keys(.6, ["⌃F"], "Float the latest image", 2.6); s.keys(3.1, ["Scroll"], "Fainter or clearer", 5.7); s.keys(6.6, ["Drag"], "Select its text", 8.1); s.keys(8.3, ["⌘C"], "Copy it", 9.9)
    s.write()

def screen_text():
    s = Scene("screen-text", 372, 404, 9, 5, "Copy text from the screen", "Option backquote and a drag over a slide in a video call copy its text; a message says how many lines.")
    s.add(f'<g filter="url(#soft)">{box(26, 66, 320, 230, 10, "#23253a")}</g>' + text(50, 116, "Lake trip", 22, "#fff", 700) + text(50, 150, "Meet at 10 on Sunday", 15, "#d6d8ea") + text(50, 178, "Bring a blanket", 15, "#d6d8ea")
          + '<circle cx="306" cy="254" r="24" fill="#5a5f86"/><circle cx="306" cy="247" r="8.5" fill="#c9ccea"/><path d="M290 268a16 13 0 0 1 32 0" fill="#c9ccea"/>')
    area(s, 40, 86, 200, 106, 1.5, 3.2, .45)
    s.add(s.show(3.5, 8.3, glass(80, 306, 212, 76, 14) + f'<circle cx="104" cy="326" r="7.5" fill="{INK}"/>' + icon("check", 104, 326, 9, "#fff", 1.6) + text(122, 330.5, "Copied 3 lines of text", 13, INK, 550) + text(96, 352, "Lake trip", 12, SOFT) + text(96, 368, "Meet at 10 on Sunday", 12, SOFT)))
    s.pointer([(0, {"x": 24, "y": 60}), (1.3, {"x": 40, "y": 86}), (1.6, {}), (2.8, {"x": 240, "y": 192}), (5, {}), (8.6, {"x": 24, "y": 60})])
    s.keys(.4, ["⌥`"], "Copy text you can't select", 3.0)
    s.write()

def paste_stack():
    s = Scene("paste-stack", 372, 404, 11, 1.6, "Paste several things in order", "Three clips wait in the paste stack; each press of Control Shift V pastes the next one into a form.")
    values, times = ("Mai Tran", "12 Lake Street", "Two tickets"), (2.6, 4.4, 6.2)
    s.add(window(26, 58, 320, 128, "Boat trip"))
    for i, name in enumerate(("Name", "Address", "Order")):
        yy = 94 + i * 29
        s.add(text(42, yy + 15, name, 11, SOFT, 600), shade(100, yy, 230, 23, 6, .055), s.show(times[i], 10.4, text(108, yy + 15.5, values[i], 12), .12))
    for n in range(4):
        begin, end, left = (0 if n == 0 else times[n - 1]), (times[n] if n < 3 else 10.4), values[n:]
        high = 58 + (len(left) * 32 if left else 34) + 38
        p = glass(41, 198, 290, high, 18) + icon("stack", 62, 219, 14, SOFT) + text(76, 223.5, "Paste Stack", 13, INK, 650) + text(316, 223.5, str(len(left)), 12, SOFT, 600, "end")
        for i, value in enumerate(left):
            yy = 238 + i * 32
            p += (box(55, yy, 262, 29, 7, BLUE, 'fill-opacity=".2"') if i == 0 else "") + text(77, yy + 18.5, str(i + 1), 11, SOFT, 500, "end") + icon("lines", 94, yy + 14.5, 11, SOFT, 1) + text(109, yy + 19, value, 13)
        if not left: p += text(56, 250, "Copy things one after another.", 12, SOFT) + text(56, 266, "They line up here.", 12, SOFT)
        foot = 198 + high - 42
        p += text(56, foot + 18, "⌃⇧V pastes the next one", 11, SOFT) + white(268, foot, 50, 28) + text(293, foot + 18.5, "Stop", 12.5, INK, 600, "middle")
        s.add(s.show(begin, end, p, .1))
    s.keys(2.1, ["⌃⇧V"], "Paste the next one", 7.4)
    s.write()

def timers():
    s = Scene("timers", 760, 250, 13, 6.4, "Timers above the Dock", "A task is added with Option Command T; its ring goes from green to yellow to red as the time runs out, then glows until it's clicked, and offers five more minutes or Done.")
    s.add(f'<g filter="url(#soft)">{box(540, 196, 212, 46, 15, "#fff", 'fill-opacity=".5"')}</g>' + "".join(box(550 + i * 40, 203, 32, 32, 8, c) for i, c in enumerate(("#4a90e2", "#61c554", "#f4bf4f", "#ec5f57", "#9a78ee"))))
    r, cy, plus, first, second = 25, 208, 42, 102, 162
    disc = lambda cx: f'<g filter="url(#low)"><circle cx="{cx}" cy="{cy}" r="{r}" fill="#f0e4fb" fill-opacity=".92"/></g><circle cx="{cx}" cy="{cy}" r="{r - .5}" fill="none" stroke="url(#rim)"/>'
    around = 2 * 3.14159 * 19.5
    track = lambda cx: f'<circle cx="{cx}" cy="{cy}" r="19.5" fill="none" stroke="{INK}" stroke-opacity=".13" stroke-width="5"/>'
    def arc(cx, colour, left): return f'<circle cx="{cx}" cy="{cy}" r="19.5" fill="none" stroke="{colour}" stroke-width="5" stroke-linecap="round" stroke-dasharray="{around * left:.1f} 200" transform="rotate(-90 {cx} {cy})"/>'
    label = lambda cx, words, colour=INK, size=15: text(cx, cy + 5.2, words, size, colour, 650, "middle")
    s.add(disc(plus), s.show(0, 1.0, icon("plus", plus, cy, 17), .1), s.show(1.0, 3.6, icon("close", plus, cy, 15), .1), s.show(3.6, 13, icon("plus", plus, cy, 17), .1))
    # One is running already; the pill opens beside the rings.
    s.add(s.show(0, 3.7, disc(first) + track(first) + arc(first, "#62c466", .7) + label(first, "31")))
    add = f'<g filter="url(#soft)">{box(137, 182, 380, 52, 26, "#f1e4fb", 'fill-opacity=".94"')}</g>' + rim(137, 182, 380, 52, 26)
    add += shade(145, 190, 107, 36, 18, .1) + icon("timer", 166, 208, 15, SOFT) + text(180, 214, "25 min", 17, INK, 650) + icon("up", 454, 208, 15, INK, 2) + "".join(box(478 + i * 6, 200, 3, 17, 1.5, SOFT) for i in range(3))
    add += s.show(0, 1.7, text(266, 213.5, "Task name", 16, FAINT), .1) + s.typed(1.8, 2.9, 266, 213.5, "Bake a cake", 16, width=92)
    s.add(s.show(1.0, 3.6, add))
    s.add(s.show(3.7, 12.6, disc(first) + track(first) + arc(first, "#62c466", .68) + label(first, "30"), .01))
    run = disc(second) + track(second)
    steps = [(3.7, 1.0, "25"), (4.3, .86, "21"), (4.8, .72, "18"), (5.3, .6, "15"), (5.8, .46, "11"), (6.3, .34, "8"), (6.8, .24, "6"), (7.3, .16, "4"), (7.8, .07, "2"), (8.3, 0, "")]
    for (a, left, words), (b, _, _) in zip(steps, steps[1:]): run += s.show(a, b, arc(second, "#62c466" if left > .5 else "#f6cf45" if left > .2 else "#ea4b3c", left) + label(second, words), .06)
    s.add(s.animate([(0, {"opacity": 0}), (8.3, {"opacity": 0}), (8.7, {"opacity": .85}), (9.1, {"opacity": .3}), (9.5, {"opacity": .85}), (9.9, {"opacity": .3}), (10.2, {"opacity": .7}), (10.4, {"opacity": 0})], f'<circle cx="{second}" cy="{cy}" r="29" fill="#ea4b3c" filter="url(#glow)"/>'))
    s.add(s.show(3.7, 12.6, run))
    red = f'<circle cx="{second}" cy="{cy}" r="19.5" fill="none" stroke="#ea4b3c" stroke-width="5"/>'
    s.add(s.show(8.3, 10.3, red + label(second, "!", "#ea4b3c", 18), .1), s.show(10.3, 12.6, red + label(second, "0", "#ea4b3c", 18) + f'<circle cx="{second}" cy="{cy}" r="{r}" fill="none" stroke="{BLUE}" stroke-width="1.6"/>', .1))
    pop = f'<g filter="url(#soft)">{box(17, 122, 330, 52, 26, "#f1e4fb", 'fill-opacity=".94"')}</g>' + rim(17, 122, 330, 52, 26) + text(37, 146, "Bake a cake", 14, INK, 650) + text(37, 162, "Time's up · 14:20", 11.5, SOFT, 500)
    pop += shade(230, 130, 65, 36, 18, .1) + text(262.5, 152.5, "+5 min", 12.5, INK, 650, "middle") + f'<circle cx="321" cy="148" r="18" fill="{BLUE}"/>' + icon("check", 321, 148, 14, "#fff", 2.2)
    s.add(s.show(10.4, 12.6, pop))
    s.pointer([(0, {"x": 330, "y": 120, "opacity": 0}), (8.8, {"x": 330, "y": 120, "opacity": 0}), (9.1, {"opacity": 1}), (10.1, {"x": second + 8, "y": cy + 8}), (10.9, {}), (11.6, {"x": 326, "y": 154}), (12.5, {"opacity": 1}), (12.8, {"opacity": 0})])
    s.keys(.5, ["⌥⌘T"], "Minutes, a name, Return", 3.5); s.keys(8.6, ["Click"], "Five more minutes, or done", 12.4)
    s.write()


for scene in (shelf, ask_ai, translate, translate_image, capture, floating, screen_text, paste_stack, timers): scene()
