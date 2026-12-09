"""Cuts the raw preview clips (branch previews-out) into App Store app previews.

  python3 make.py <folder with the clips> <store folder>

For each language: Now (the price clock grows and touches its low and high), a day with solar panels,
a day with the battery, then Insights; crossfaded, 886x1920 at 30 fps, H.264 with a silent stereo
track, the status bar clock set to 18:15 like the app's own clock. Writes
<store>/<locale>/previews/1-tour.mp4 and 1-tour.txt (the poster frame)."""
import os, subprocess, sys
from PIL import Image

LOCALES = {"en-GB": "en", "da": "da"}
# (clip, seconds after the screen first shows, length)
CUTS = [("now", 0.0, 9.0), ("solar", 1.3, 10.0), ("battery", 0.6, 6.5), ("insights", 0.1, 3.4)]
FADE = 0.45
FONT = "/usr/share/fonts/opentype/inter/Inter-Bold.otf"
W, H = 886, 1920


def first_shown(path):
    """Seconds until the app's first screen is drawn: the frame after launch has a nearly white
    middle; the first one with content in it is where the clip starts."""
    out = "/tmp/_probe"
    os.makedirs(out, exist_ok=True)
    for f in os.listdir(out):
        os.remove(os.path.join(out, f))
    subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", "fps=10,scale=132:-1", f"{out}/%04d.png"], check=True)
    frames = sorted(os.listdir(out))
    seen_white = False
    for i, f in enumerate(frames):
        im = Image.open(os.path.join(out, f)).convert("L").crop((10, 60, 122, 240))
        px = im.tobytes()
        dark = sum(1 for p in px if p < 200) / len(px)
        if dark < 0.002:
            seen_white = True
        elif seen_white and dark > 0.006:
            return i / 10
    raise SystemExit(f"no app screen found in {path}")


def make(clips, store, loc, short):
    parts = []
    for name, after, length in CUTS:
        src = os.path.join(clips, f"{short}-{name}.mp4")
        start = first_shown(src) + after
        parts.append((src, start, length))
    inputs, chains = [], []
    for i, (src, start, length) in enumerate(parts):
        # Cut in the filter graph: seeking these variable-frame-rate files with -ss lands about a second off.
        inputs += ["-i", src]
        # The simulator writes a frame only when the screen changes, so a still end is padded out.
        chains.append(f"[{i}:v]fps=30,trim=start={start:.2f},setpts=PTS-STARTPTS,tpad=stop_mode=clone:stop_duration={length:.2f},"
                      f"trim=duration={length:.2f},setpts=PTS-STARTPTS,scale={W}:-2,crop={W}:{H}:0:0,setsar=1,"
                      f"format=yuv420p,settb=AVTB[v{i}]")
    # crossfades
    last, offset = "v0", parts[0][2] - FADE
    for i in range(1, len(parts)):
        chains.append(f"[{last}][v{i}]xfade=transition=fade:duration={FADE}:offset={offset:.2f}[x{i}]")
        last = f"x{i}"
        offset += parts[i][2] - FADE
    total = sum(p[2] for p in parts) - FADE * (len(parts) - 1)
    # status bar clock 18:15, as the app's own clock says
    # The old clock is filled in from the pixels around it (the bar behind it is blurred content on some
    # pages, so a flat box would show), then 18:15 is written in.
    chains.append(f"[{last}]delogo=x=104:y=44:w=160:h=42,"
                  f"drawtext=fontfile={FONT}:text='18\\:15':fontsize=40:fontcolor=black:x=182-text_w/2:y=65-text_h/2,"
                  f"format=yuv420p[v]")
    out_dir = os.path.join(store, loc, "previews")
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, "1-tour.mp4")
    cmd = (["ffmpeg", "-v", "error", "-y"] + inputs +
           ["-f", "lavfi", "-t", f"{total:.2f}", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000",
            "-filter_complex", ";".join(chains), "-map", "[v]", "-map", f"{len(parts)}:a",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-profile:v", "high", "-level", "4.0", "-preset", "slow", "-crf", "18",
            "-r", "30", "-c:a", "aac", "-b:a", "256k", "-shortest", "-movflags", "+faststart", out])
    subprocess.run(cmd, check=True)
    open(os.path.join(out_dir, "1-tour.txt"), "w").write("00:00:05:00\n")
    print(loc, out, f"{total:.1f} s")


if __name__ == "__main__":
    for loc, short in LOCALES.items():
        make(sys.argv[1], sys.argv[2], loc, short)
