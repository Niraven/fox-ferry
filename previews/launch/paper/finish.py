"""Score and encode the eleven-second paper film from the Blender frames."""

import argparse
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sound import Harbor, encode, measure


def main(out, portrait):
    track = Harbor()
    # A low, dry pulse on the creases leaves room for the two sides of the stamp.
    track.texture(0, 10.8, 0.10, -0.4, "air")
    track.mallet(0.13, 57, 0.16, -0.35, 1.4, True)
    for t, pitch in [(1.44, 64), (1.93, 67), (2.65, 71)]:
        track.texture(t, 0.21, 0.36, -0.26, "paper")
        track.mallet(t + 0.08, pitch, 0.105, -0.2, 0.82)
    for t, pan in [(2.85, -0.65), (4.18, -0.1), (5.45, 0.52)]:
        track.texture(t, 1.45, 0.21, pan, "wake")
    track.mallet(4.48, 69, 0.13, 0.1, 1.45, True)
    track.mallet(5.82, 64, 0.105, 0.3, 1.23, True)
    track.texture(6.74, 0.36, 0.33, 0.27, "paper")
    track.texture(7.16, 0.32, 0.28, 0.18, "paper")
    contact = 186 / 24
    track.texture(contact, 0.10, 0.48, 0.1, "click")
    track.mallet(contact, 38, 0.31, 0.05, 0.37)
    track.texture(7.99, 0.054, 0.19, 0.2, "click")
    track.mallet(8.22, 73, 0.18, 0.23, 1.50)
    for t, pitch in [(9.01, 57), (9.16, 64), (9.38, 68)]:
        track.mallet(t, pitch, 0.14, -0.12, 1.45, True)
    audio = out / "paper-score.wav"
    encode(track, audio, 1, 1)
    loudness, peak = measure(audio)
    encode(track, audio, 1, 10 ** (min(-18 - loudness, -1.5 - peak) / 20))
    # Tighten the tracking shot for the tall screen while keeping both landings in view.
    camera = []
    if portrait:
        approach = "(1-cos(PI*clip((on-31)/42,0,1)))/2"
        departure = "(1+cos(PI*clip((on-146)/36,0,1)))/2"
        move = f"1+.22*{approach}*{departure}"
        camera = [
            "-vf",
            f"scale=1440:2560,zoompan=z='{move}':x='iw/2-iw/zoom/2':y='ih/2-ih/zoom/2':d=1:s=720x1280:fps=24",
        ]
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-framerate",
            "24",
            "-start_number",
            "1",
            "-i",
            str(out / "frames/%04d.jpg"),
            "-i",
            str(audio),
            "-t",
            "11",
            "-af",
            "afade=t=out:st=10.55:d=0.45",
            *camera,
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-crf",
            "16",
            "-preset",
            "medium",
            "-c:a",
            "aac",
            "-b:a",
            "192k",
            "-movflags",
            "+faststart",
            str(out / "fox-ferry-paper-passage.mp4"),
        ],
        check=True,
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--portrait", action="store_true")
    args = parser.parse_args()
    main(args.output, args.portrait)
