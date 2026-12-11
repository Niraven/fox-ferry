"""Print the paper prop and send the same artwork through the local receiver."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import uuid

import cairo

RECEIVER = Path(__file__).resolve().parents[3] / "peer/desktop_link_peer.py"


def ink(ctx, rgb):
    ctx.set_source_rgb(*(int(rgb[i : i + 2], 16) / 255 for i in (0, 2, 4)))


def lettering(c, x, y, label, size, face="DejaVu Sans", bold=False):
    c.select_font_face(
        face,
        cairo.FONT_SLANT_NORMAL,
        cairo.FONT_WEIGHT_BOLD if bold else cairo.FONT_WEIGHT_NORMAL,
    )
    c.set_font_size(size)
    c.move_to(x, y)
    c.show_text(label)


def paint(c):
    ink(c, "f6ecd9")
    c.paint()
    ink(c, "142a35")
    lettering(c, 58, 149, "field-notes.pdf", 130, "URW Bookman", True)
    lettering(c, 1230, 154, "FOX FERRY", 45, bold=True)
    c.set_line_width(3)
    c.move_to(65, 205)
    c.line_to(1531, 205)
    c.stroke()
    c.save()
    c.rectangle(0, 240, 1600, 780)
    c.clip()
    # Survey contours from a common, offset series of tidal basins.
    for ring in range(1, 40):
        ink(c, "d34a2f" if ring % 6 == 0 else "264650")
        c.set_line_width(8 if ring % 6 == 0 else 3.2)
        for k in range(241):
            a = k * math.tau / 240
            r = (
                ring
                * 23
                * (
                    1
                    + 0.105 * math.sin(3 * a + 0.3)
                    + 0.045 * math.sin(7 * a)
                    + 0.04 * math.cos(5 * a + ring * 0.045)
                )
            )
            x = 1025 + 1.45 * r * math.cos(a) + ring * 3.6
            y = 654 + 0.85 * r * math.sin(a) - ring * 0.8
            if k == 0:
                c.move_to(x, y)
            else:
                c.line_to(x, y)
        c.close_path()
        c.stroke()
    c.restore()
    # A broad printed survey band becomes the coloured face of the sail.
    ink(c, "c94123")
    c.rectangle(0, 548, 1600, 78)
    c.fill()
    ink(c, "faeacf")
    for x in (86, 111, 136):
        c.arc(x, 587, 6, 0, math.tau)
        c.fill()
    c.arc(910, 587, 16, 0, math.tau)
    c.fill()
    ink(c, "d5482a")
    c.rectangle(0, 1020, 1600, 80)
    c.fill()
    ink(c, "fff2db")
    lettering(c, 62, 1072, "FOX FERRY", 36, bold=True)
    lettering(c, 1292, 1070, "MAC / LINUX", 31, "DejaVu Sans Mono")


def main(out):
    out.mkdir(parents=True, exist_ok=True)
    image = cairo.ImageSurface(cairo.FORMAT_RGB24, 1600, 1100)
    paint(cairo.Context(image))
    image.write_to_png(str(out / "paper.png"))
    pdf = out / "field-notes.pdf"
    surface = cairo.PDFSurface(str(pdf), 640, 440)
    ctx = cairo.Context(surface)
    ctx.scale(0.4, 0.4)
    paint(ctx)
    surface.finish()
    body = pdf.read_bytes()
    ticket = uuid.uuid4().hex
    digest = hashlib.sha256(body).hexdigest()
    metadata = {
        "id": ticket,
        "name": pdf.name,
        "volume": "home",
        "size": len(body),
        "sha256": digest,
    }
    payload = json.dumps(metadata).encode() + b"\n" + body
    home = out / "receiver-fixture" / ticket
    home.mkdir(parents=True)
    env = os.environ | {
        "HOME": str(home.resolve()),
        "XDG_STATE_HOME": str((home / "state").resolve()),
    }

    def upload():
        return json.loads(
            subprocess.run(
                [sys.executable, str(RECEIVER), "--upload-ticket"],
                input=payload,
                env=env,
                capture_output=True,
                check=True,
            ).stdout
        )

    first = upload()
    replay = upload()
    if not (
        first.get("ok")
        and replay.get("verified")
        and first["path"] == replay["path"]
        and first["sha256"] == digest
        and Path(first["path"]).read_bytes() == body
        and len(list(Path(first["path"]).parent.iterdir())) == 1
    ):
        raise ValueError("Receiver did not confirm the artwork and its retry")
    print(f"Confirmed {pdf.name} and same-ticket replay, SHA-256 {digest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    main(parser.parse_args().output)
