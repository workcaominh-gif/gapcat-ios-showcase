"""Render media/demo.mp4 + media/demo.gif: a captioned walkthrough built from the
screenshots in media/ (slow pan and zoom on each screen). Needs Pillow and ffmpeg.

usage: python3 scripts/make_walkthrough.py
"""
import subprocess, sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
MEDIA = ROOT / "media"
W, H, FPS = 960, 540, 12
ARIAL = "/System/Library/Fonts/Supplemental/Arial.ttf"
ARIAL_B = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
F_T = ImageFont.truetype(ARIAL_B, 34)
F_B = ImageFont.truetype(ARIAL, 21)
F_S = ImageFont.truetype(ARIAL, 16)

SLIDES = [
    ("home.jpg", "Home", ["Start driving button", "Last trip with route, distance and alert count", "Shortcuts: parking spot, video", "Question box for the assistant"]),
    ("trip-log.jpg", "Trip log", ["One card per day with distance and time", "Counts of danger alerts and reminders", "Second tab replays recorded video"]),
    ("settings.jpg", "Settings", ["Safety alerts, sound and voice, driving screen", "Trip log and video, privacy", "Help page with the how-to"]),
    ("safety-and-model-picker.jpg", "Collision warning", ["Switch on or off; it only warns, never brakes", "Pick the collision model that runs on the phone", "Default model is marked in use"]),
    ("cabin-alert.jpg", "Cabin alert", ["Countdown before a call to a saved contact; buttons for 113 and 115", "\"I am fine\" cancels it", "iOS asks to confirm; the app never dials 113 or 115 by itself"]),
    ("how-it-works.jpg", "In-app how-to", ["Mount the phone level, facing forward", "Allow camera and location", "Minimum following distance by speed (Vietnam rule)"]),
]
SECS = 4.0
FADE = 0.4
CAPTION = "Screenshot walkthrough: iOS Simulator captures with demo data, not a screen recording of a drive"

def panel(img, t):
    """300x500 window panning down the screenshot with a slight zoom-in."""
    iw, ih = img.size
    cw = iw * (1 - 0.08 * t)
    ch = cw * 500 / 300
    ch = min(ch, ih)
    cw = ch * 300 / 500
    y0 = (ih - ch) * t * 0.85
    x0 = (iw - cw) / 2
    return img.crop((int(x0), int(y0), int(x0 + cw), int(y0 + ch))).resize((300, 500), Image.LANCZOS)

def slide_frame(img, title, bullets, t, idx, n):
    f = Image.new("RGB", (W, H), (14, 17, 22))
    d = ImageDraw.Draw(f)
    f.paste(panel(img, t), (60, 20))
    d.rounded_rectangle((56, 16, 364, 524), radius=18, outline=(70, 80, 90), width=3)
    d.text((430, 70), title, font=F_T, fill=(110, 231, 200))
    y = 140
    for b in bullets:
        d.text((430, y), "- " + b, font=F_B, fill=(225, 230, 235))
        y += 62
    for i in range(n):
        d.ellipse((430 + i * 22, 470, 442 + i * 22, 482), fill=(110, 231, 200) if i == idx else (60, 66, 74))
    d.text((430, 500), CAPTION, font=ImageFont.truetype(ARIAL, 12), fill=(130, 140, 150))
    return f

def main():
    imgs = [Image.open(MEDIA / s[0]).convert("RGB") for s in SLIDES]
    out = MEDIA / "demo.mp4"
    p = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}",
                          "-r", str(FPS), "-i", "-", "-vcodec", "libx264", "-crf", "28", "-preset", "slow",
                          "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(out)], stdin=subprocess.PIPE)
    nf = int(SECS * FPS); nfade = int(FADE * FPS)
    prev_last = None
    for i, (s, im) in enumerate(zip(SLIDES, imgs)):
        for k in range(nf):
            fr = slide_frame(im, s[1], s[2], k / (nf - 1), i, len(SLIDES))
            if prev_last is not None and k < nfade:
                fr = Image.blend(prev_last, fr, (k + 1) / nfade)
            p.stdin.write(fr.tobytes())
            last = fr
        prev_last = last
    p.stdin.close(); p.wait()
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(out), "-vf",
                    "fps=8,scale=480:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=96[p];[b][p]paletteuse=dither=bayer:bayer_scale=4",
                    str(MEDIA / "demo.gif")], check=True)

if __name__ == "__main__":
    sys.exit(main())
