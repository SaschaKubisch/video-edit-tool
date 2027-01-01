#!/usr/bin/env python3
"""Compares frames the app drew with the Python tool's picture of the same frames
(check-real.sh colour).

The Python tool's picture: the Blackmagic RAW SDK decodes the frame (decoder.py, 16 bit),
ffmpeg applies the "Gen 5 Film to Video" LUT with tetrahedral interpolation (convert.py).
The app's picture: its composition, which the viewer plays and the export writes, drawn
from the same frame decoded by Blackmagic's media extension. Both are scaled to 1024
pixels wide and compared in 8-bit RGB.

The limit was set before this check was first run: PSNR at least 35 dB on every frame.
It comes from the measurement of 29 December 2026 on the branch spike/braw-swift
(braw-test/README.md): the same two decoders, frame 30 of one clip, gave 36.2 dB with
this LUT, through an H.264 export. 35 dB leaves about 1 dB for other frames. The check
also requires that the frame drawn without the LUT is below the limit, so that it can
tell a look that is missing from one that is there.

The originals are only read. Nothing is written beside the app's PNGs.
"""

import os
import subprocess
import sys
import tempfile

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
from convert import escape_filter_path  # noqa: E402
from decoder import BrawSourceDecoder  # noqa: E402

LIMIT_DB = 35.0
WIDTH = 1024
LUT = os.path.join(os.environ.get("VE_LUT_ROOT", "/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT"),
                   "Blackmagic Design", "Blackmagic Gen 5 Film to Video.cube")


def ffmpeg_rgb(arguments, filters, data=None):
    scale = f"scale={WIDTH}:-2:flags=area+accurate_rnd+full_chroma_int,format=rgb24"
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", *arguments, "-vf", ",".join([*filters, scale]),
           "-frames:v", "1", "-f", "rawvideo", "-"]
    out = subprocess.run(cmd, input=data, capture_output=True, check=True).stdout
    return np.frombuffer(out, np.uint8).reshape(-1, WIDTH, 3).astype(float)


def python_picture(decoder, clip, frame, lut):
    info = decoder.probe(clip)
    with tempfile.TemporaryFile() as raw:
        decoder.write_frame_range(clip, 1, raw, frame, frame + 1)
        raw.seek(0)
        data = raw.read()
    filters = [f"lut3d=file={escape_filter_path(lut)}:interp=tetrahedral"] if lut else []
    return ffmpeg_rgb(["-f", "rawvideo", "-pix_fmt", "gbrp16le", "-s", f"{info.width}x{info.height}", "-i", "-"],
                      filters, data)


def compare(a, b):
    """PSNR in dB, and the mean difference per channel in levels of 255."""
    if a.shape != b.shape:
        raise SystemExit(f"colour: the pictures differ in size: {a.shape} and {b.shape}")
    mse = np.mean((a - b) ** 2)
    psnr = float("inf") if mse == 0 else 10 * np.log10(255 ** 2 / mse)
    return psnr, np.mean(a - b, axis=(0, 1))


def main(manifest):
    decoder = BrawSourceDecoder()
    decoder.check()
    with open(manifest, encoding="utf-8") as f:
        rows = [line.rstrip("\n").split("\t") for line in f if line.strip()]
    if len(rows) != 3:
        raise SystemExit(f"colour: three frames are needed, there are {len(rows)}")
    failed = 0
    for clip, frame, graded, recorded in rows:
        frame = int(frame)
        with_lut = python_picture(decoder, clip, frame, LUT)
        decoded, _ = compare(ffmpeg_rgb(["-i", recorded], []), python_picture(decoder, clip, frame, None))
        psnr, shift = compare(ffmpeg_rgb(["-i", graded], []), with_lut)
        missing, _ = compare(ffmpeg_rgb(["-i", recorded], []), with_lut)
        ok = psnr >= LIMIT_DB and missing < LIMIT_DB
        failed += not ok
        print(f"colour: {'ok    ' if ok else 'FAILED'} {os.path.basename(clip)} frame {frame}: "
              f"with the look {psnr:.1f} dB (limit {LIMIT_DB:.0f}), mean app minus Python "
              f"R {shift[0]:+.2f} G {shift[1]:+.2f} B {shift[2]:+.2f} of 255; "
              f"decoders alone {decoded:.1f} dB; without the look {missing:.1f} dB")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
