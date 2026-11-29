"""Synthesize ProjectMT3's Opening CG (Assets/Videos/cg.mp4) via ffmpeg/ffprobe.

Requirements: Python 3.10+ and ffmpeg/ffprobe in PATH (or /opt/homebrew/bin).

Preserves the exact frame-aligned narration timeline and BGM balance from the
original Opening CG (+0.00ms start drift against Data/Subtitles/Opening_CG.json),
using expressive cinematic transitions instead of uniform fade-to-black cuts:
  - Intro -> op1      : Gentle dawn fade-in (0.60s)
  - op1 -> op2        : Warm cross-dissolve (0.60s)
  - op2 -> op3        : Geographic match cross-dissolve (0.50s)
  - op3 -> Black 1    : Poetic slow fade-to-black (0.60s)
  - Black 1 -> op4    : Instant thunderclap hard cut (0.00s)
  - op4 -> op5        : Peak-velocity smash hard cut + 3-frame lightning impact flash
  - op5 -> op6        : Smoke-curtain cross-dissolve out of lens-engulfing dust (0.80s)
  - op6 -> op7a       : Escalating battle cross-dissolve (0.30s)
  - op7a -> op7b      : Kinetic action hard cut on sentence break (51.633s)
  - op7b -> op8       : Dramatic contrast breath dip-to-dark (0.25s out / 0.20s in)
  - op8 -> Black 2    : Crisp fade-to-black cliffhanger (0.40s)
"""

from __future__ import annotations

from array import array
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

DIRECTORY = Path(__file__).resolve().parent
CLIP_DIR = DIRECTORY / "drafts" / "opening_cg"
OUTPUT = DIRECTORY / "cg.mp4"
VOICE_TIMINGS_REF = DIRECTORY / "Opening_CG.voice_timings.json"

FPS = 30
SAMPLE_RATE = 48_000
SAMPLES_PER_FRAME = SAMPLE_RATE // FPS
OUT_W, OUT_H = 1920, 1080

INTRO_HOLD_SECONDS = 1.0
BGM_FILENAME = "The Spire and the Unfinished Oath - CG BGM"
BGM_INTRO_GAIN = 0.18
BGM_NARRATION_GAIN = 0.035

# Canonical voice anchor layout (identical frame slots to Opening_CG.voice_timings.json).
# Tuple: (slot_id, duration_or_audio_stem, trailing_pad_seconds_after_voice)
VOICE_SLOTS = [
    ("intro", INTRO_HOLD_SECONDS, 0.0),
    ("op1", "File 01", 0.4),
    ("op2", "File 02", 0.4),
    ("op3", "File 03", 0.4),
    ("black1", "File 04", 0.0),
    ("op4", "File 05", 0.0),
    ("op5", "File 06", 0.3),
    ("op6", "File 07", 0.4),
    ("op7", "File 08", 0.4),
    ("op8", "File 09", 0.3),
    ("black2", "File 10", 0.0),
]

# File 08 sentence split: S1 ends 51.412s, S2 starts 51.860s -> cut cleanly at +201 frames (51.633s).
OP7A_OFFSET_FRAMES = 201


@dataclass(frozen=True)
class ClipSpec:
    filename: str
    start_s: float = 0.0
    speed: float = 1.0
    audio_speed: float | None = None  # Defaults to speed; set 1.0 to keep native SFX pitch on slow-mo video
    smooth_slow: bool = False         # Use frame-blended interpolation when speed < 0.75
    sfx_gain: float = 0.08
    impact_flash_s: float = 0.0       # Brief white-gold flash decay on smash-cut entry


CLIP_SPECS: dict[str, ClipSpec] = {
    "op1": ClipSpec("op1_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.11),
    "op2": ClipSpec("op2_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.10),
    "op3": ClipSpec("op3_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.15),
    # Slow monumental high-altitude descent (0.00s -> 1.85s of 7s start-only clip):
    # spire bottom emerges smoothly from top cloud eye down to ~50% screen height,
    # keeping an endless octagonal shaft with ZERO roof visible, then smash-cuts to op5!
    "op4": ClipSpec(
        "op4_raw.mp4",
        start_s=0.0,
        speed=1.85 / (134 / FPS),
        audio_speed=1.0,
        smooth_slow=True,
        sfx_gain=0.055,
    ),
    # Locked-camera fast shockwave sweep (0.00-3.15s op5_shockwave_head_raw.mp4 seamlessly blended
    # at peak lens-engulfment into op5_dust_tail_raw.mp4) -> 100% dust-covered smoke-curtain out
    "op5": ClipSpec("op5_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.045, impact_flash_s=0.10),
    "op6": ClipSpec("op6_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.095),
    "op7a": ClipSpec("op7a_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.055),
    "op7b": ClipSpec("op7b_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.042),
    "op8": ClipSpec("op8_raw.mp4", start_s=0.0, speed=1.0, sfx_gain=0.11),
}


def find_bin(name: str) -> str:
    env_path = os.environ.get("PATH", "")
    search_path = f"/opt/homebrew/bin:/usr/local/bin:{env_path}"
    found = shutil.which(name, path=search_path)
    if not found:
        raise FileNotFoundError(f"Required executable not found: {name}")
    return found


FFMPEG = find_bin("ffmpeg")


def resolve_audio(stem: str) -> Path:
    matches = sorted(
        p for p in DIRECTORY.iterdir()
        if p.is_file() and p.stem == stem and p.suffix.lower() in {".wav", ".m4a", ".mp3", ".flac", ".ogg"}
    )
    if len(matches) != 1:
        raise FileNotFoundError(f"Expected 1 audio file for stem {stem!r}, found {matches}")
    return matches[0]


def decode_stereo_f32(path: Path, af: str | None = None, ss: float | None = None, t: float | None = None) -> tuple[array, array]:
    cmd = [FFMPEG, "-v", "error"]
    if ss is not None and ss > 0:
        cmd += ["-ss", f"{ss:.6f}"]
    cmd += ["-i", str(path)]
    if t is not None:
        cmd += ["-t", f"{t:.6f}"]
    if af:
        cmd += ["-af", af]
    cmd += ["-ar", str(SAMPLE_RATE), "-ac", "2", "-f", "f32le", "-"]
    raw = subprocess.check_output(cmd)
    interleaved = array("f")
    interleaved.frombytes(raw)
    return interleaved[0::2], interleaved[1::2]


def write_wav_stereo_f32(path: Path, left: array, right: array) -> None:
    n = len(left)
    interleaved = array("f", [0.0]) * (n * 2)
    interleaved[0::2] = left
    interleaved[1::2] = right
    cmd = [
        FFMPEG, "-y", "-v", "error",
        "-f", "f32le", "-ar", str(SAMPLE_RATE), "-ac", "2", "-i", "pipe:0",
        "-c:a", "pcm_f32le", str(path),
    ]
    subprocess.run(cmd, input=interleaved.tobytes(), check=True)


def add_scaled(dst_l: array, dst_r: array, src_l: array, src_r: array,
               start_sample: int, gain: float, fade_in_samples: int = 0,
               fade_out_samples: int = 0) -> None:
    total = len(dst_l)
    count = min(len(src_l), total - start_sample)
    if count <= 0:
        return
    for i in range(count):
        env = gain
        if fade_in_samples > 0 and i < fade_in_samples:
            env *= i / fade_in_samples
        if fade_out_samples > 0 and i >= count - fade_out_samples:
            env *= max(0.0, (count - 1 - i) / fade_out_samples)
        idx = start_sample + i
        dst_l[idx] += src_l[i] * env
        dst_r[idx] += src_r[i] * env


@dataclass
class ShotNode:
    shot: str | None          # None = pure black screen
    start_frame: int          # Timeline frame where this shot starts contributing (may overlap prev for xfade)
    end_frame: int            # Timeline frame where this shot finishes (exact boundary)
    fade_in_frames: int = 0   # Black fade-in (used only when not xfade-in)
    fade_out_frames: int = 0  # Black fade-out (used only when not xfade-out)
    xfade_in_frames: int = 0  # Cross-dissolve overlap with previous shot (0 = hard cut or black fade)

    @property
    def frames(self) -> int:
        return self.end_frame - self.start_frame


def render_shot_part(node: ShotNode, out_path: Path) -> None:
    if node.shot is None:
        cmd = [
            FFMPEG, "-y", "-v", "error",
            "-f", "lavfi", "-i", f"color=c=black:s={OUT_W}x{OUT_H}:r={FPS}",
            "-frames:v", str(node.frames),
            "-c:v", "libx264", "-crf", "12", "-preset", "fast", "-pix_fmt", "yuv420p",
            str(out_path),
        ]
        subprocess.run(cmd, check=True)
        return

    spec = CLIP_SPECS[node.shot]
    src_path = CLIP_DIR / spec.filename
    if not src_path.is_file():
        raise FileNotFoundError(f"Missing raw clip for {node.shot}: {src_path}")

    vf_parts = []
    if abs(spec.speed - 1.0) > 1e-4:
        vf_parts.append(f"setpts=PTS/{spec.speed:.6f}")
    if spec.smooth_slow:
        vf_parts.append(f"minterpolate=fps={FPS}:mi_mode=blend")
    else:
        vf_parts.append(f"fps={FPS}")
    vf_parts.append(f"scale={OUT_W}:{OUT_H}:flags=lanczos")
    vf_parts.append("unsharp=3:3:0.35:3:3:0.0")
    vf_parts.append(f"trim=start_frame=0:end_frame={node.frames}")
    vf_parts.append("setpts=PTS-STARTPTS")
    # Brief lightning-impact white flash decay on smash-cut entry (op5)
    if spec.impact_flash_s > 0:
        vf_parts.append(f"fade=t=in:st=0:d={spec.impact_flash_s:.3f}:color=white")
    if node.fade_in_frames > 0:
        vf_parts.append(f"fade=t=in:s=0:n={node.fade_in_frames}")
    if node.fade_out_frames > 0:
        start_out = max(0, node.frames - node.fade_out_frames)
        vf_parts.append(f"fade=t=out:s={start_out}:n={node.fade_out_frames}")

    cmd = [FFMPEG, "-y", "-v", "error"]
    if spec.start_s > 0:
        cmd += ["-ss", f"{spec.start_s:.6f}"]
    cmd += [
        "-i", str(src_path),
        "-an",
        "-vf", ",".join(vf_parts),
        "-frames:v", str(node.frames),
        "-r", str(FPS),
        "-c:v", "libx264", "-crf", "12", "-preset", "fast", "-pix_fmt", "yuv420p",
        str(out_path),
    ]
    subprocess.run(cmd, check=True)
    print(
        f"  rendered {node.shot:4s}: {node.frames:3d} frames "
        f"[{node.start_frame / FPS:6.3f}s -> {node.end_frame / FPS:6.3f}s] "
        f"(xfade_in={node.xfade_in_frames}f, speed={spec.speed:.3f}x)"
    )


def main() -> None:
    # 1. Measure exact narration frame slots (0-frame drift vs Opening_CG.voice_timings.json)
    slot_bounds: dict[str, tuple[int, int]] = {}
    voice_tracks: list[tuple[int, int, array, array]] = []
    cursor = 0
    v_idx = 0
    for slot_id, dur_or_stem, pad_s in VOICE_SLOTS:
        pad_f = round(pad_s * FPS)
        if isinstance(dur_or_stem, str):
            audio_path = resolve_audio(dur_or_stem)
            vl, vr = decode_stereo_f32(audio_path)
            base_f = math.ceil(len(vl) / SAMPLES_PER_FRAME)
            v_idx += 1
            voice_tracks.append((v_idx, cursor, vl, vr))
        else:
            base_f = round(dur_or_stem * FPS)
        end_f = cursor + base_f + pad_f
        slot_bounds[slot_id] = (cursor, end_f)
        cursor = end_f

    total_frames = cursor
    total_samples = total_frames * SAMPLES_PER_FRAME
    print(f"Total timeline: {total_frames} frames ({total_frames / FPS:.3f}s)")

    if VOICE_TIMINGS_REF.is_file():
        ref = json.loads(VOICE_TIMINGS_REF.read_text(encoding="utf-8"))
        for (idx, start_f, vl, _), r in zip(voice_tracks, ref):
            start_s = start_f / FPS
            end_s = start_s + len(vl) / SAMPLE_RATE
            diff_start_ms = (start_s - r["start_time"]) * 1000.0
            diff_end_ms = (end_s - r["end_time"]) * 1000.0
            print(
                f"  Voice {idx:2d}: {start_s:7.3f} - {end_s:7.3f} s "
                f"(vs ref start {diff_start_ms:+.2f}ms, end {diff_end_ms:+.2f}ms)"
            )
            if abs(diff_start_ms) > 1.0:
                raise RuntimeError(f"Voice {idx} start drifted by {diff_start_ms:.2f}ms!")

    # 2. Build expressive cinematic visual timeline with cross-dissolves, smash cuts & contrast dips
    # All frame endpoints align cleanly with voice boundaries; overlapping shots cross-dissolve via xfade.
    xf_12 = 18  # 0.60s warm dissolve op1 -> op2
    xf_23 = 15  # 0.50s geographic match dissolve op2 -> op3
    xf_56 = 24  # 0.80s smoke-curtain dissolve out of engulfed dust wall op5 -> op6
    xf_67 = 9   # 0.30s fire-to-siege dissolve op6 -> op7a

    op7_s, op7_e = slot_bounds["op7"]
    op7_split = op7_s + OP7A_OFFSET_FRAMES
    # Brief dramatic contrast dip between outer-gate siege (op7b) and hushed throne hall (op8)
    op8_s, op8_e = slot_bounds["op8"]
    dip_mid = op8_s - 4  # op7b dips to black right before Voice 9, op8 fades up smoothly into Voice 9

    nodes = [
        ShotNode(None,   slot_bounds["intro"][0],  slot_bounds["intro"][1]),
        ShotNode("op1",  slot_bounds["op1"][0],    slot_bounds["op1"][1],    fade_in_frames=18),
        ShotNode("op2",  slot_bounds["op2"][0] - xf_12, slot_bounds["op2"][1], xfade_in_frames=xf_12),
        ShotNode("op3",  slot_bounds["op3"][0] - xf_23, slot_bounds["op3"][1], fade_out_frames=18, xfade_in_frames=xf_23),
        ShotNode(None,   slot_bounds["black1"][0], slot_bounds["black1"][1]),
        ShotNode("op4",  slot_bounds["op4"][0],    slot_bounds["op4"][1]),  # Thunderclap hard cut in, peak-plunge smash cut out
        ShotNode("op5",  slot_bounds["op5"][0],    slot_bounds["op5"][1]),  # Smash cut + lightning impact flash in
        ShotNode("op6",  slot_bounds["op6"][0] - xf_56, slot_bounds["op6"][1], xfade_in_frames=xf_56),
        ShotNode("op7a", op7_s - xf_67,            op7_split,               xfade_in_frames=xf_67),
        ShotNode("op7b", op7_split,                dip_mid,                 fade_out_frames=8),
        ShotNode("op8",  dip_mid,                  op8_e,                   fade_in_frames=6, fade_out_frames=12),
        ShotNode(None,   slot_bounds["black2"][0], slot_bounds["black2"][1]),
    ]

    # Sanity-check exact output length produced by chaining nodes with xfade/concat
    assembled_frames = nodes[0].frames
    for node in nodes[1:]:
        assembled_frames += node.frames - node.xfade_in_frames
    if assembled_frames != total_frames:
        raise RuntimeError(f"Visual timeline mismatch: assembled {assembled_frames} vs expected {total_frames}")

    # 3. Mix 3-bus stereo master audio at 48 kHz
    mix_l = array("f", [0.0]) * total_samples
    mix_r = array("f", [0.0]) * total_samples

    # Bus 1: Narration (100% untouched original voice tracks)
    for _, start_f, vl, vr in voice_tracks:
        add_scaled(mix_l, mix_r, vl, vr, start_f * SAMPLES_PER_FRAME, 1.0)

    # Bus 2: Original BGM with exact intro/narration ducking & ending fade
    bgm_path = resolve_audio(BGM_FILENAME)
    bgm_l, bgm_r = decode_stereo_f32(bgm_path)
    bgm_len = min(len(bgm_l), total_samples)
    intro_end = min(round(INTRO_HOLD_SECONDS * SAMPLE_RATE), bgm_len)
    ramp = min(round(0.25 * SAMPLE_RATE), intro_end)
    fade_end = min(round(0.50 * SAMPLE_RATE), bgm_len)
    for i in range(bgm_len):
        if i < intro_end - ramp:
            g = BGM_INTRO_GAIN
        elif i < intro_end:
            t = (i - (intro_end - ramp)) / max(ramp, 1)
            g = BGM_INTRO_GAIN + (BGM_NARRATION_GAIN - BGM_INTRO_GAIN) * t
        else:
            g = BGM_NARRATION_GAIN
        if i >= bgm_len - fade_end:
            g *= max(0.0, (bgm_len - 1 - i) / max(fade_end, 1))
        mix_l[i] += bgm_l[i] * g
        mix_r[i] += bgm_r[i] * g

    # Bus 3: Subtle vocal-pocket-EQ'd Google Flow environmental SFX aligned to each visual node
    for idx, node in enumerate(nodes):
        if node.shot is None:
            continue
        spec = CLIP_SPECS[node.shot]
        if spec.sfx_gain <= 0:
            continue
        src_path = CLIP_DIR / spec.filename
        unit_dur_s = node.frames / FPS
        a_speed = spec.speed if spec.audio_speed is None else spec.audio_speed
        af_parts = []
        if abs(a_speed - 1.0) > 1e-4:
            af_parts.append(f"atempo={a_speed:.6f}")
        af_parts.append("highpass=f=45")
        af_parts.append("equalizer=f=1200:t=q:w=1.2:g=-4")
        af_parts.append("alimiter=limit=0.55:level=disabled")
        sl, sr = decode_stereo_f32(
            src_path,
            af=",".join(af_parts),
            ss=spec.start_s,
            t=unit_dur_s * a_speed + 0.05,
        )
        target_samples = node.frames * SAMPLES_PER_FRAME
        sl = sl[:target_samples]
        sr = sr[:target_samples]
        next_xf = nodes[idx + 1].xfade_in_frames if idx + 1 < len(nodes) else 0
        fi_f = max(node.fade_in_frames, node.xfade_in_frames)
        fo_f = max(node.fade_out_frames, next_xf)
        fi_samp = max(round(0.04 * SAMPLE_RATE), fi_f * SAMPLES_PER_FRAME)
        fo_samp = max(round(0.06 * SAMPLE_RATE), fo_f * SAMPLES_PER_FRAME)
        if node.shot in {"op4", "op5"}:
            fi_samp = round(0.015 * SAMPLE_RATE)  # Preserve thunderclap & smash-impact punch
        add_scaled(
            mix_l, mix_r, sl, sr,
            node.start_frame * SAMPLES_PER_FRAME,
            spec.sfx_gain,
            fade_in_samples=fi_samp,
            fade_out_samples=fo_samp,
        )

    peak = max(max(abs(x) for x in mix_l), max(abs(x) for x in mix_r), 1e-9)
    print(f"Master mix peak before limiting: {20 * math.log10(peak):.2f} dBFS")
    if peak > 0.96:
        scale = 0.96 / peak
        for i in range(total_samples):
            mix_l[i] *= scale
            mix_r[i] *= scale

    # 4. Render parts & assemble via ffmpeg filter_complex (exact xfade dissolves + hard cuts)
    with tempfile.TemporaryDirectory(prefix="mt3_cg_") as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)
        audio_wav = tmp_dir / "master_audio.wav"
        write_wav_stereo_f32(audio_wav, mix_l, mix_r)

        part_paths: list[Path] = []
        for idx, node in enumerate(nodes):
            part = tmp_dir / f"part_{idx:02d}_{node.shot or 'black'}.mp4"
            render_shot_part(node, part)
            part_paths.append(part)

        # Build filter_complex chaining parts with exact xfade (for dissolves) and concat (for cuts)
        inputs: list[str] = []
        for p in part_paths:
            inputs += ["-i", str(p)]
        audio_input_idx = len(part_paths)
        inputs += ["-i", str(audio_wav)]

        fc_lines: list[str] = []
        # Normalize timebase to 1/30 on every stream so xfade/concat are frame-exact
        for i in range(len(part_paths)):
            fc_lines.append(f"[{i}:v]settb=1/{FPS},fps={FPS},setpts=PTS-STARTPTS[v{i}]")

        cur_label = "v0"
        cur_frames = nodes[0].frames
        for i in range(1, len(nodes)):
            nxt = f"v{i}"
            out = f"m{i}"
            xf = nodes[i].xfade_in_frames
            if xf > 0:
                offset_s = (cur_frames - xf) / FPS
                dur_s = xf / FPS
                fc_lines.append(
                    f"[{cur_label}][{nxt}]xfade=transition=fade:duration={dur_s:.6f}:offset={offset_s:.6f},settb=1/{FPS}[{out}]"
                )
                cur_frames += nodes[i].frames - xf
            else:
                fc_lines.append(f"[{cur_label}][{nxt}]concat=n=2:v=1:a=0,settb=1/{FPS}[{out}]")
                cur_frames += nodes[i].frames
            cur_label = out

        fc_lines.append(f"[{cur_label}]trim=start_frame=0:end_frame={total_frames},setpts=PTS-STARTPTS[vout]")

        tmp_out = OUTPUT.with_name(".cg.tmp.mp4")
        try:
            cmd = [
                FFMPEG, "-y", "-v", "error",
                *inputs,
                "-filter_complex", ";".join(fc_lines),
                "-map", "[vout]",
                "-map", f"{audio_input_idx}:a:0",
                "-frames:v", str(total_frames),
                "-c:v", "libx264", "-crf", "20", "-preset", "slow",
                "-profile:v", "high", "-pix_fmt", "yuv420p", "-r", str(FPS),
                "-c:a", "aac", "-b:a", "192k", "-ar", str(SAMPLE_RATE), "-ac", "2",
                "-movflags", "+faststart",
                "-shortest",
                str(tmp_out),
            ]
            subprocess.run(cmd, check=True)
            tmp_out.replace(OUTPUT)
        finally:
            tmp_out.unlink(missing_ok=True)

    print(f"Created {OUTPUT} ({total_frames / FPS:.3f}s, {OUT_W}x{OUT_H} @ {FPS}fps)")


if __name__ == "__main__":
    main()
