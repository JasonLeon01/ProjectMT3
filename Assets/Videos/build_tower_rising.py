"""Synthesize ProjectMT3's Mid-Game Tower Rising CG (Assets/Videos/tower-rising.mp4).

Requirements: Python 3.10+ and ffmpeg/ffprobe in PATH (or /opt/homebrew/bin).

Source: Assets/Videos/drafts/tower_rising/tower_rising_raw.mp4 (Google Flow
Omni 1.2 Flash Frames-to-Video using the exact same master tower keyframe as
Opening CG op4/op5).

Timeline (5.000s @ 30fps, 1920x1080 16:9, H.264 + AAC 48kHz stereo):
  - Trims 0.60s of slow initial buildup so the clip opens directly in violent
    seismic shaking (continuing the 1.5s in-game ScreenShake seamlessly).
  - 0.00s - 2.50s: Intense shaking + debris tumbling, enhanced with subtle
    edge-safe procedural seismic camera tremor peaking at tear-free lift-off.
  - 2.40s - 4.30s: Explosive dust blast & rapid accelerating skyward ascent.
  - 4.20s - 5.00s: Smooth fade-to-black while the spire is soaring upward.
"""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess

DIRECTORY = Path(__file__).resolve().parent
SOURCE = DIRECTORY / "drafts" / "tower_rising" / "tower_rising_raw.mp4"
OUTPUT = DIRECTORY / "tower-rising.mp4"

FPS = 30
SAMPLE_RATE = 48_000
OUT_W, OUT_H = 1920, 1080
PAD_W, PAD_H = 1984, 1116  # 1.033x overscale giving 32x18 px margin for seismic camera tremor

TRIM_START = 0.60
DURATION = 5.00
TOTAL_FRAMES = round(DURATION * FPS)
FADE_OUT_START = 4.20
FADE_OUT_DUR = 0.80


def find_bin(name: str) -> str:
    env_path = os.environ.get("PATH", "")
    search_path = f"/opt/homebrew/bin:/usr/local/bin:{env_path}"
    found = shutil.which(name, path=search_path)
    if not found:
        raise FileNotFoundError(f"Required executable not found: {name}")
    return found


FFMPEG = find_bin("ffmpeg")


def main() -> None:
    if not SOURCE.is_file():
        raise FileNotFoundError(f"Missing raw tower-rising clip: {SOURCE}")

    # Procedural edge-safe seismic tremor:
    # Strong high-frequency earthquake during 0.0-2.4s, sharp jolt at 2.4s lift-off,
    # tapering into low heavy rumble during rapid ascent (never exceeds +-16px x / +-14px y).
    mx = (PAD_W - OUT_W) // 2
    my = (PAD_H - OUT_H) // 2
    env = "if(lt(t,2.4),1.0,exp(-(t-2.4)/0.75))"
    shake_x = f"{mx}+({env})*(7*sin(2*PI*13.7*t+0.4)+5*sin(2*PI*19.3*t+1.7))"
    shake_y = f"{my}+({env})*(6*sin(2*PI*15.1*t+1.1)+4*sin(2*PI*22.9*t+2.5))"

    vf = ",".join([
        f"fps={FPS}",
        f"scale={PAD_W}:{PAD_H}:flags=lanczos",
        f"crop={OUT_W}:{OUT_H}:x='{shake_x}':y='{shake_y}'",
        "unsharp=3:3:0.35:3:3:0.0",
        f"trim=start_frame=0:end_frame={TOTAL_FRAMES}",
        "setpts=PTS-STARTPTS",
        f"fade=t=out:st={FADE_OUT_START:.3f}:d={FADE_OUT_DUR:.3f}",
    ])

    af = ",".join([
        "volume=-14.5dB",
        "alimiter=limit=0.22:level=disabled",
        "afade=t=in:st=0:d=0.15",
        f"afade=t=out:st={FADE_OUT_START:.3f}:d={FADE_OUT_DUR:.3f}",
        f"apad=whole_dur={DURATION:.6f}",
        f"atrim=0:{DURATION:.6f}",
        "asetpts=PTS-STARTPTS",
    ])

    tmp_out = OUTPUT.with_name(".tower-rising.tmp.mp4")
    try:
        cmd = [
            FFMPEG, "-y", "-v", "error",
            "-ss", f"{TRIM_START:.6f}",
            "-i", str(SOURCE),
            "-vf", vf,
            "-af", af,
            "-frames:v", str(TOTAL_FRAMES),
            "-r", str(FPS),
            "-c:v", "libx264", "-crf", "19", "-preset", "slow",
            "-profile:v", "high", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k", "-ar", str(SAMPLE_RATE), "-ac", "2",
            "-movflags", "+faststart",
            str(tmp_out),
        ]
        subprocess.run(cmd, check=True)
        tmp_out.replace(OUTPUT)
    finally:
        tmp_out.unlink(missing_ok=True)

    print(f"Created {OUTPUT} ({DURATION:.3f}s, {OUT_W}x{OUT_H} @ {FPS}fps)")


if __name__ == "__main__":
    main()
