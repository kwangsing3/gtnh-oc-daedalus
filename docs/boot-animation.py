"""Renders the Daedalus boot animation to docs/boot-animation.gif (shown in README.md).

Reads the maze, wing pixels, letters, colors and credit from lib/graphics/logo.lua and follows the timing
of logo.bootAnimation(), so the GIF stays in step with the game. Each OC text cell is drawn as two square
pixels (top and bottom), as the half-block characters show them in game.

    python docs/boot-animation.py

Needs Pillow. GIF frames shorter than 20 ms are slowed to 100 ms by browsers, so events are grouped into
frames of FRAME_MS.
"""
import math
import re
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
LOGO = (ROOT / "lib" / "graphics" / "logo.lua").read_text(encoding="utf-8")
OUT = ROOT / "docs" / "boot-animation.gif"

CELL_W, CELL_H = 10, 20  # one OC text cell; a pixel is CELL_W x CELL_H/2
MARGIN_X, MARGIN_Y = 3, 1  # cells around the logo
FRAME_MS = 40
HOLD_MS = 2500


def lua_block(name):
    match = re.search(r"local " + name + r" = \{(.*?)\n\}", LOGO, re.S)
    return match.group(1)


def color(name):
    return int(re.search(name + r" = (0x[0-9A-Fa-f]+)", LOGO).group(1), 16)


maze = re.findall(r'"([01]+)"', lua_block("maze"))
wing_pixels = [tuple(map(int, p)) for p in re.findall(r"\{(\d+), (\d+)\}", re.search(r"local wingPixels = \{(.*)\}", LOGO).group(1))]
wing_cells = [(int(a), int(b), c) for a, b, c in re.findall(r'\{(\d+), (\d+), "(.)"\}', re.search(r"local wingCells = \{(.*)\}", LOGO).group(1))]
glyphs = {k: re.findall(r'"([01]+)"', v) for k, v in re.findall(r"(\w) = \{([^}]*)\}", lua_block("glyphs"))}
rings = [int(c, 16) for c in re.findall(r"0x[0-9A-Fa-f]+", re.search(r"rings = \{([^}]*)\}", LOGO).group(1))]
WING, BRASS, CREDIT = color("wing"), color("brass"), color("credit")
credit = re.search(r'logo.credit = "([^"]*)"', LOGO).group(1)
word = re.search(r'local word = "([^"]*)"', LOGO).group(1)
MAZE_W, MAZE_H = int(re.search(r"logo.mazeWidth = (\d+)", LOGO).group(1)), int(re.search(r"logo.mazeHeight = (\d+)", LOGO).group(1))
LETTERS_W = int(re.search(r"logo.lettersWidth = (\d+)", LOGO).group(1))

# Wall pixels per color class, outside in, then clockwise from the top-left (as logo.lua sorts them)
size = len(maze)
order = {1: [], 2: [], 3: []}
for y in range(size):
    for x in range(size):
        if maze[y][x] == "1":
            depth = min(x, y, size - 1 - x, size - 1 - y)
            cls = 1 if depth == 0 else (2 if depth <= 2 else 3)
            angle = math.atan2(y - 5, x - 5) - math.atan2(-5, -5)
            if angle < 0:
                angle += 2 * math.pi
            order[cls].append((depth, angle, x, y))
for cls in order:
    order[cls].sort()

# Screen: the logo centred as bootAnimation() centres it, with a margin
total_w = MAZE_W + 3 + LETTERS_W
cols, rows = total_w + 2 * MARGIN_X, MAZE_H + 2 + 2 * MARGIN_Y
ox, oy = MARGIN_X, MARGIN_Y  # maze top-left cell
letters_x = ox + MAZE_W + 3

pixels = {}  # (px, py) in screen pixels -> color
texts = {}  # (cx, cy) -> (char, color)


def rgb(value):
    return ((value >> 16) & 255, (value >> 8) & 255, value & 255)


font = None
for candidate in ("consola.ttf", "DejaVuSansMono.ttf", "Menlo.ttc"):
    try:
        font = ImageFont.truetype(candidate, int(CELL_H * 0.8))
        break
    except OSError:
        pass
if font is None:
    font = ImageFont.load_default()


def render():
    image = Image.new("RGB", (cols * CELL_W, rows * CELL_H), (0, 0, 0))
    draw = ImageDraw.Draw(image)
    half = CELL_H // 2
    for (px, py), value in pixels.items():
        if value:
            draw.rectangle([px * CELL_W, py * half, (px + 1) * CELL_W - 1, (py + 1) * half - 1], fill=rgb(value))
    for (cx, cy), (char, value) in texts.items():
        draw.text((cx * CELL_W, cy * CELL_H + CELL_H * 0.05), char, font=font, fill=rgb(value))
    return image


def maze_pixel(x, y, value):
    pixels[(ox + x, 2 * oy + y)] = value


def wing(value):
    for cx, cy, char in wing_cells:
        top = 2 * (oy + cy)
        # each wing cell holds one wing pixel: ▀ the top one, ▄ the bottom one
        pixels[(ox + cx, top if char == "▀" else top + 1)] = value


def letter(i):
    glyph = glyphs[word[i]]
    lx = letters_x + i * 5
    for gy, line in enumerate(glyph):
        for gx, bit in enumerate(line):
            if bit == "1":
                pixels[(lx + gx, 2 * (oy + 1) + gy)] = BRASS


def credit_line():
    start = letters_x + LETTERS_W - len(credit)
    for i, char in enumerate(credit):
        texts[(start + i, oy + MAZE_H + 1)] = (char, CREDIT)


# Timeline (seconds), as logo.bootAnimation()
events = []
t = 0.0


def at(delay, action):
    global t
    t += delay
    events.append((t, action))


for cls in (1, 2, 3):
    for i, (_, _, x, y) in enumerate(order[cls]):
        at(0.12 if (i == 0 and cls > 1) else 0.012, lambda x=x, y=y, cls=cls: maze_pixel(x, y, rings[cls - 1]))
at(0.12, lambda: wing(WING))
for _ in range(3):
    at(0.06, lambda: wing(0))
    at(0.06, lambda: wing(WING))
for i in range(len(word)):
    at(0.11, lambda i=i: letter(i))
at(0.11, credit_line)

frames, durations = [render()], []
frame_end = FRAME_MS / 1000
index = 0
while index < len(events):
    while index < len(events) and events[index][0] <= frame_end:
        events[index][1]()
        index += 1
    durations.append(FRAME_MS)
    frames.append(render())
    frame_end += FRAME_MS / 1000
durations.append(HOLD_MS)

frames[0].save(OUT, save_all=True, append_images=frames[1:], duration=durations, loop=0, optimize=True)
print(f"{OUT.relative_to(ROOT)}: {len(frames)} frames, {sum(durations) / 1000:.2f} s, {OUT.stat().st_size} bytes")
