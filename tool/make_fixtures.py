#!/usr/bin/env python3
"""Generates the comic test pages used by test/removal_benchmark_test.dart.

For every scenario three images are written to test/fixtures/removal/:
  <name>_page.png   the comic page with lettering (input)
  <name>_clean.png  the same page without lettering (ground truth)
  <name>_mask.png   the exact lettering pixels (white)
and <name>.json with OCR-like line boxes (tight ink box, jittered and padded
the way ML Kit returns them) and the region type.

Everything is drawn at 2x and downscaled, so outlines and letters are
anti-aliased like real scans. Fonts: Comic Relief and Anton (OFL).
Run:  python3 tool/make_fixtures.py
"""
import json
import math
import os
import random

from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = os.path.join(os.path.dirname(__file__), '..', 'test', 'fixtures', 'removal')
FONT_DIR = '/usr/share/fonts/truetype/google-fonts/ofl'
LETTER = os.path.join(FONT_DIR, 'comicrelief', 'ComicRelief-Bold.ttf')
SFX = os.path.join(FONT_DIR, 'anton', 'Anton-Regular.ttf')
S = 2  # supersampling


def font(path, px):
    return ImageFont.truetype(path, px * S)


class Page:
    def __init__(self, w, h, seed):
        self.w, self.h = w, h
        self.rng = random.Random(seed)
        self.art = Image.new('RGB', (w * S, h * S), (255, 255, 255))
        self.d = ImageDraw.Draw(self.art)
        # Lettering layer: RGBA, composited over the art.
        self.text = Image.new('RGBA', (w * S, h * S), (0, 0, 0, 0))
        self.td = ImageDraw.Draw(self.text)
        self.regions = []

    # ---- artwork -------------------------------------------------------
    def sky(self, top, bottom, c0, c1, box=None):
        x0, y0, x1, y1 = box or (0, 0, self.w, self.h)
        for y in range(y0 * S, y1 * S):
            t = (y - y0 * S) / max(1, (y1 - y0) * S)
            c = tuple(round(c0[i] + (c1[i] - c0[i]) * t) for i in range(3))
            self.d.line([(x0 * S, y), (x1 * S, y)], fill=c)

    def screentone(self, box, color=(40, 40, 60), step=7, r=1.4):
        x0, y0, x1, y1 = box
        for y in range(y0, y1, step):
            off = (y // step) % 2 * step / 2
            for x in range(x0, x1, step):
                cx, cy = (x + off) * S, y * S
                self.d.ellipse([cx - r * S, cy - r * S, cx + r * S, cy + r * S], fill=color)

    def hatch(self, box, color=(30, 30, 30), step=6, width=1):
        x0, y0, x1, y1 = box
        for k in range(-(y1 - y0), x1 - x0, step):
            self.d.line([((x0 + k) * S, y1 * S), ((x0 + k + (y1 - y0)) * S, y0 * S)], fill=color, width=width * S)
        # clip by redrawing the outside is not needed: callers use panels.

    def buildings(self, box):
        x0, y0, x1, y1 = box
        x = x0
        while x < x1:
            bw = self.rng.randint(40, 90)
            bh = self.rng.randint((y1 - y0) // 3, (y1 - y0) - 20)
            col = self.rng.choice([(120, 128, 150), (150, 140, 130), (95, 105, 125), (170, 160, 150)])
            self.d.rectangle([x * S, (y1 - bh) * S, min(x + bw, x1) * S, y1 * S], fill=col, outline=(20, 20, 25), width=2 * S)
            for wy in range(y1 - bh + 10, y1 - 10, 16):
                for wx in range(x + 8, min(x + bw, x1) - 10, 14):
                    lit = self.rng.random() < 0.35
                    self.d.rectangle([wx * S, wy * S, (wx + 7) * S, (wy + 9) * S],
                                     fill=(250, 220, 120) if lit else (60, 70, 90), outline=(20, 20, 25), width=S)
            x += bw

    def speed_lines(self, cx, cy, box, n=60, color=(20, 20, 20)):
        x0, y0, x1, y1 = box
        for k in range(n):
            a = k / n * 2 * math.pi + self.rng.random() * 0.05
            r0 = self.rng.randint(80, 140)
            r1 = 600
            self.d.line([((cx + math.cos(a) * r0) * S, (cy + math.sin(a) * r0) * S),
                         ((cx + math.cos(a) * r1) * S, (cy + math.sin(a) * r1) * S)],
                        fill=color, width=max(1, int(self.rng.random() * 2.5 * S)))

    def character(self, cx, cy, size=1.0, skin=(245, 205, 170), hair=(70, 40, 25), shirt=(60, 110, 200)):
        k = size
        d = self.d

        def P(x, y):
            return ((cx + x * k) * S, (cy + y * k) * S)

        ow = max(2, int(3 * k)) * S // 1
        # body / shirt
        d.polygon([P(-95, 120), P(95, 120), P(120, 260), P(-120, 260)], fill=shirt, outline=(15, 15, 15))
        d.line([P(-95, 120), P(-120, 260)], fill=(15, 15, 15), width=ow)
        d.line([P(95, 120), P(120, 260)], fill=(15, 15, 15), width=ow)
        for fx in (-50, -10, 35, 70):  # folds
            d.line([P(fx, 150), P(fx + 12, 240)], fill=(25, 45, 90), width=2 * S)
        # neck
        d.rectangle([P(-25, 80), P(25, 125)], fill=skin, outline=(15, 15, 15), width=ow // 2)
        # head
        d.ellipse([P(-75, -95), P(75, 100)], fill=skin, outline=(15, 15, 15), width=ow)
        # shading on the face (hatching on the right cheek)
        for yy in range(-40, 70, 7):
            d.line([P(40, yy), P(62, yy + 14)], fill=(150, 100, 75), width=S)
        # hair with strands
        d.polygon([P(-80, -30), P(-70, -100), P(-10, -125), P(60, -110), P(85, -40), P(55, -75), P(10, -60), P(-40, -72)],
                  fill=hair, outline=(10, 10, 10))
        for sx in range(-60, 70, 12):
            d.line([P(sx, -100), P(sx + 8, -70)], fill=(150, 110, 80), width=S)
        # eyes
        for ex in (-32, 32):
            d.ellipse([P(ex - 16, -20), P(ex + 16, 2)], fill=(255, 255, 255), outline=(10, 10, 10), width=2 * S)
            d.ellipse([P(ex - 6, -15), P(ex + 6, -3)], fill=(40, 90, 60))
            d.ellipse([P(ex - 3, -12), P(ex + 3, -6)], fill=(0, 0, 0))
            d.line([P(ex - 18, -32), P(ex + 18, -36)], fill=(20, 15, 10), width=3 * S)  # brow
        # nose + mouth
        d.line([P(0, 5), P(-8, 35), P(4, 38)], fill=(60, 30, 20), width=2 * S)
        d.arc([P(-28, 45), P(28, 72)], 20, 160, fill=(120, 30, 30), width=3 * S)

    def panel(self, box, width=4):
        x0, y0, x1, y1 = box
        self.d.rectangle([x0 * S, y0 * S, x1 * S, y1 * S], outline=(10, 10, 10), width=width * S)

    def gutters(self, panels):
        """White gutters: everything outside the panels is cleared."""
        mask = Image.new('L', self.art.size, 255)
        md = ImageDraw.Draw(mask)
        for (x0, y0, x1, y1) in panels:
            md.rectangle([x0 * S, y0 * S, x1 * S, y1 * S], fill=0)
        self.art.paste((255, 255, 255), (0, 0), mask)
        for p in panels:
            self.panel(p)

    # ---- balloons --------------------------------------------------------
    def balloon(self, cx, cy, a, b, tail=None, fill=(255, 255, 255), outline=(10, 10, 10), ow=3, shade=None):
        d = self.d
        T = []
        if tail:
            tx, ty = tail
            T = [((cx - a * 0.25) * S, cy * S), ((cx + a * 0.05) * S, cy * S), (tx * S, ty * S)]
            d.polygon(T, fill=outline)
            for i in range(3):
                pass
        d.ellipse([(cx - a) * S, (cy - b) * S, (cx + a) * S, (cy + b) * S], fill=outline)
        if tail:
            # tail interior
            tx, ty = tail
            inner = [((cx - a * 0.25 + ow) * S, cy * S), ((cx + a * 0.05 - ow) * S, cy * S),
                     ((tx + (cx - tx) * 0.08) * S, (ty - (ty - cy) * 0.08 - ow) * S)]
            d.polygon(inner, fill=fill)
        self._fill_ellipse(cx, cy, a - ow, b - ow, fill, shade)

    def _fill_ellipse(self, cx, cy, a, b, fill, shade):
        if shade is None:
            self.d.ellipse([(cx - a) * S, (cy - b) * S, (cx + a) * S, (cy + b) * S], fill=fill)
            return
        # vertical shading inside the ellipse
        grad = Image.new('RGB', (int(2 * a * S), int(2 * b * S)))
        gd = ImageDraw.Draw(grad)
        for y in range(grad.height):
            t = y / max(1, grad.height - 1)
            c = tuple(round(fill[i] + (shade[i] - fill[i]) * t) for i in range(3))
            gd.line([(0, y), (grad.width, y)], fill=c)
        m = Image.new('L', grad.size, 0)
        ImageDraw.Draw(m).ellipse([0, 0, grad.width - 1, grad.height - 1], fill=255)
        self.art.paste(grad, (int((cx - a) * S), int((cy - b) * S)), m)

    def cloud(self, cx, cy, a, b, fill=(255, 255, 255), ow=3):
        bumps = []
        n = 11
        for i in range(n):
            t = i / n * 2 * math.pi
            bumps.append((cx + math.cos(t) * a, cy + math.sin(t) * b, min(a, b) * 0.42))
        for (x, y, r) in bumps:
            self.d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill=(10, 10, 10))
        self.d.ellipse([(cx - a) * S, (cy - b) * S, (cx + a) * S, (cy + b) * S], fill=(10, 10, 10))
        for (x, y, r) in bumps:
            r2 = r - ow
            self.d.ellipse([(x - r2) * S, (y - r2) * S, (x + r2) * S, (y + r2) * S], fill=fill)
        self.d.ellipse([(cx - a + ow) * S, (cy - b + ow) * S, (cx + a - ow) * S, (cy + b - ow) * S], fill=fill)
        # thought dots
        for k, r in enumerate((9, 6, 4)):
            x, y = cx - a * 0.6 - k * 16, cy + b + 14 + k * 14
            self.d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill=(10, 10, 10))
            self.d.ellipse([(x - r + 2) * S, (y - r + 2) * S, (x + r - 2) * S, (y + r - 2) * S], fill=fill)

    def jagged(self, cx, cy, a, b, fill=(255, 250, 240), ow=3, spikes=18):
        pts_o, pts_i = [], []
        for i in range(spikes * 2):
            t = i / (spikes * 2) * 2 * math.pi
            f = 1.0 if i % 2 == 0 else 0.78
            pts_o.append(((cx + math.cos(t) * a * f) * S, (cy + math.sin(t) * b * f) * S))
            pts_i.append(((cx + math.cos(t) * (a * f - ow * 1.6)) * S, (cy + math.sin(t) * (b * f - ow * 1.6)) * S))
        self.d.polygon(pts_o, fill=(10, 10, 10))
        self.d.polygon(pts_i, fill=fill)

    def caption_box(self, box, fill=(255, 238, 170), ow=3):
        x0, y0, x1, y1 = box
        self.d.rectangle([x0 * S, y0 * S, x1 * S, y1 * S], fill=(10, 10, 10))
        self.d.rectangle([(x0 + ow) * S, (y0 + ow) * S, (x1 - ow) * S, (y1 - ow) * S], fill=fill)

    # ---- lettering -------------------------------------------------------
    def letter(self, lines, cx, cy, px, color=(15, 15, 15), stroke=None, stroke_w=0, typ='speech',
               fnt=LETTER, in_bubble=True, line_gap=1.18):
        f = font(fnt, px)
        boxes = []
        chars = []
        total_h = len(lines) * px * line_gap
        y = cy - total_h / 2
        for ln in lines:
            l, t, r, b = self.td.textbbox((0, 0), ln, font=f, stroke_width=stroke_w * S)
            w = r - l
            x = cx * S - w / 2 - l
            yy = y * S - t + (px * line_gap * S - (b - t)) / 2
            self.td.text((x, yy), ln, font=f, fill=color + (255,),
                         stroke_width=stroke_w * S, stroke_fill=(stroke + (255,)) if stroke else None)
            bb = self.td.textbbox((x, yy), ln, font=f, stroke_width=stroke_w * S)
            boxes.append([v / S for v in bb])
            cs = []
            for i, ch in enumerate(ln):
                if ch == ' ':
                    continue
                cx0 = x + f.getlength(ln[:i])
                cb = self.td.textbbox((cx0, yy), ch, font=f, stroke_width=stroke_w * S)
                cs.append([v / S for v in cb])
            chars.append(cs)
            y += px * line_gap
        # ML Kit style boxes: a little padding, jittered.
        def ml(box, k):
            l, t, r, b = box
            j = lambda: self.rng.uniform(-k, k)
            pad = max(0.5, (b - t) * 0.06)
            return [round(l - pad + j(), 1), round(t - pad + j(), 1), round(r + pad + j(), 1), round(b + pad + j(), 1)]
        ocr = [ml(b, 1.5) for b in boxes]
        sym = [[ml(c, 1.0) for c in cs] for cs in chars]
        self.regions.append({'type': typ, 'lines': [{'box': b, 'text': t, 'chars': c} for b, t, c in zip(ocr, lines, sym)],
                             'inBubble': in_bubble})

    # ---- output ----------------------------------------------------------
    def save(self, name):
        os.makedirs(OUT, exist_ok=True)
        clean = self.art.resize((self.w, self.h), Image.LANCZOS)
        page_hi = self.art.copy()
        page_hi.paste(self.text, (0, 0), self.text)
        page = page_hi.resize((self.w, self.h), Image.LANCZOS)
        alpha = self.text.split()[3].resize((self.w, self.h), Image.LANCZOS)
        mask = alpha.point(lambda v: 255 if v > 12 else 0)
        clean.save(os.path.join(OUT, f'{name}_clean.png'))
        page.save(os.path.join(OUT, f'{name}_page.png'))
        mask.save(os.path.join(OUT, f'{name}_mask.png'))
        with open(os.path.join(OUT, f'{name}.json'), 'w') as fh:
            json.dump({'name': name, 'width': self.w, 'height': self.h, 'regions': self.regions}, fh, indent=1)


def white_bubbles():
    p = Page(640, 460, 1)
    p.sky(0, 460, (150, 190, 235), (235, 225, 210))
    p.buildings((0, 240, 640, 460))
    p.character(470, 250, 0.95)
    p.balloon(190, 110, 150, 70, tail=(300, 230))
    p.letter(['WE HAVE TO GET OUT', 'OF THE CITY BEFORE', 'THEY FIND US!'], 190, 108, 19)
    p.balloon(470, 70, 120, 48, tail=(455, 150))
    p.letter(['WAIT... DID YOU', 'HEAR THAT?'], 470, 68, 17)
    p.gutters([(6, 6, 634, 454)])
    p.save('white_bubbles')


def colored_bubbles():
    p = Page(640, 460, 2)
    p.sky(0, 460, (60, 40, 90), (200, 90, 80))
    p.speed_lines(320, 260, (0, 0, 640, 460), color=(250, 200, 120))
    p.balloon(180, 120, 140, 70, tail=(250, 240), fill=(255, 240, 150))
    p.letter(['THE GENERATOR IS', 'GOING TO BLOW!'], 180, 118, 20)
    p.balloon(460, 300, 150, 75, tail=(380, 430), fill=(205, 230, 255), shade=(140, 185, 235))
    p.letter(['STAY CALM AND', 'FOLLOW MY LEAD.'], 460, 296, 20, color=(20, 30, 70))
    p.gutters([(6, 6, 634, 454)])
    p.save('colored_bubbles')


def small_text():
    p = Page(520, 360, 3)
    p.sky(0, 360, (210, 220, 230), (170, 180, 200))
    p.screentone((0, 180, 520, 360))
    p.balloon(140, 90, 90, 40, tail=(200, 160))
    p.letter(['psst... over here.', 'quietly!'], 140, 88, 11)
    p.caption_box((300, 30, 500, 80))
    p.letter(['MEANWHILE, ACROSS TOWN...'], 400, 55, 11, typ='caption')
    p.gutters([(6, 6, 514, 354)])
    p.save('small_text')


def large_text():
    p = Page(620, 420, 4)
    p.sky(0, 420, (240, 120, 60), (250, 220, 120))
    p.speed_lines(310, 210, (0, 0, 620, 420))
    p.balloon(310, 200, 260, 140, tail=(480, 400))
    p.letter(['GET DOWN!', 'NOW!!'], 310, 196, 56)
    p.gutters([(6, 6, 614, 414)])
    p.save('large_text')


def multi_bubbles():
    p = Page(700, 520, 5)
    p.sky(0, 520, (180, 210, 240), (250, 250, 240))
    p.character(150, 330, 0.8, shirt=(200, 60, 60))
    p.character(560, 340, 0.8, hair=(230, 200, 90), skin=(200, 150, 110))
    # two connected balloons
    p.balloon(170, 90, 120, 55, tail=(160, 210))
    p.balloon(310, 150, 100, 48)
    p.letter(['ARE YOU SURE', 'ABOUT THIS?'], 165, 88, 17)
    p.letter(['ABSOLUTELY', 'NOT.'], 315, 150, 17)
    # two close balloons
    p.balloon(470, 80, 85, 45, tail=(520, 190))
    p.balloon(640, 90, 55, 40)
    p.letter(['THEN WHY', 'COME?'], 470, 78, 16)
    p.letter(['FUN!'], 640, 90, 16)
    p.gutters([(6, 6, 694, 514)])
    p.save('multi_bubbles')


def text_over_character():
    p = Page(600, 480, 6)
    p.sky(0, 480, (230, 230, 210), (190, 200, 220))
    p.hatch((0, 330, 600, 480), color=(150, 150, 160), step=8)
    p.character(300, 230, 1.15)
    # Caption lettered straight across the face and shirt (white letters
    # with a black outline, a common style) and black narration on skin.
    p.letter(['I NEVER WANTED', 'THIS POWER.'], 300, 300, 26, color=(255, 255, 255), stroke=(10, 10, 10),
             stroke_w=2, typ='caption', in_bubble=False)
    p.letter(['he whispered'], 300, 175, 15, typ='other', in_bubble=False)
    p.gutters([(6, 6, 594, 474)])
    p.save('text_over_character')


def text_over_background():
    p = Page(680, 440, 7)
    p.sky(0, 440, (40, 60, 120), (230, 150, 90))
    p.buildings((0, 160, 680, 440))
    p.screentone((0, 0, 680, 140), color=(230, 230, 255), step=9, r=1.2)
    p.letter(['NEO-TOKYO, 2099.'], 340, 110, 34, color=(255, 220, 40), stroke=(10, 10, 10), stroke_w=2,
             typ='caption', in_bubble=False)
    p.letter(['THE NIGHT THE LIGHTS WENT OUT'], 340, 330, 18, color=(255, 255, 255), stroke=(15, 15, 15),
             stroke_w=2, typ='caption', in_bubble=False)
    p.gutters([(6, 6, 674, 434)])
    p.save('text_over_background')


def irregular_bubbles():
    p = Page(680, 460, 8)
    p.sky(0, 460, (120, 160, 120), (60, 90, 60))
    p.hatch((0, 0, 680, 460), color=(40, 70, 40), step=10)
    p.cloud(200, 140, 150, 80)
    p.letter(['I WONDER IF SHE', 'STILL REMEMBERS', 'ME...'], 200, 138, 17)
    p.jagged(490, 300, 175, 115)
    p.letter(['AAARGH!', 'MY ARM!'], 490, 298, 28, typ='speech')
    p.gutters([(6, 6, 674, 454)])
    p.save('irregular_bubbles')


def sound_effect():
    p = Page(600, 420, 9)
    p.sky(0, 420, (90, 120, 200), (40, 50, 90))
    p.speed_lines(300, 230, (0, 0, 600, 420), color=(230, 230, 250))
    p.buildings((0, 280, 600, 420))
    p.letter(['BOOM!'], 300, 170, 110, color=(255, 120, 20), stroke=(20, 10, 10), stroke_w=4, typ='sfx',
             fnt=SFX, in_bubble=False)
    p.gutters([(6, 6, 594, 414)])
    p.save('sound_effect')


if __name__ == '__main__':
    for fn in (white_bubbles, colored_bubbles, small_text, large_text, multi_bubbles,
               text_over_character, text_over_background, irregular_bubbles, sound_effect):
        fn()
    print('written to', os.path.normpath(OUT))
