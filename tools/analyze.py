"""Analyse une musique et choisit les moments que le joueur devra taper.

    .venv/Scripts/python tools/analyze.py chemin/vers/musique.mp3

Produit :
    songs/<nom>.ogg      la musique, lue par le jeu
    songs/<nom>.json     les notes
    previews/<nom>.wav   la musique avec un clic sur chaque note, pour verifier a l'oreille
"""

import argparse
import json
from pathlib import Path

import librosa
import numpy as np
import soundfile as sf

ROOT = Path(__file__).resolve().parent.parent
HOP = 256  # une mesure toutes les ~6 ms a 44,1 kHz
DETECTION_DELAY = 0.013  # retard moyen de la detection, mesure sur songs/demo.ogg


def detect_onsets(y, sr):
    """SuperFlux : renvoie le temps de chaque attaque et sa force entre 0 et 1."""
    mel = librosa.feature.melspectrogram(
        y=y, sr=sr, n_fft=2048, hop_length=HOP, n_mels=138, fmin=27.5, fmax=16000
    )
    # Compression moderee : en decibels, les charlestons masqueraient basse et melodie.
    level = np.sqrt(mel)
    level = np.log1p(10 * level / max(level.max(), 1e-9))
    flux = librosa.onset.onset_strength(
        S=level, sr=sr, hop_length=HOP, lag=2, max_size=3
    )
    frames = librosa.onset.onset_detect(onset_envelope=flux, sr=sr, hop_length=HOP)
    if len(frames) == 0:
        return np.array([]), np.array([])
    times = librosa.frames_to_time(frames, sr=sr, hop_length=HOP) - DETECTION_DELAY
    times = np.maximum(times, 0)
    force = flux[frames] / np.percentile(flux[frames], 95)
    return times, np.clip(force, 0, 1)


def off_beat(times, beats):
    """Vrai pour les attaques qui ne tombent pas sur un temps."""
    if len(beats) < 2:
        return np.zeros(len(times), dtype=bool)
    nearest = np.abs(times[:, None] - beats[None, :]).min(axis=1)
    return nearest > np.median(np.diff(beats)) / 8


def select(times, score, min_gap, max_notes):
    """Garde les meilleurs scores, sans jamais placer deux notes trop proches."""
    kept = []
    for i in np.argsort(-score):
        if len(kept) >= max_notes:
            break
        if all(abs(times[i] - times[k]) >= min_gap for k in kept):
            kept.append(i)
    return np.array(sorted(kept), dtype=int)


def write_ogg(path, audio, sr):
    # Ecriture par blocs : libsndfile peut planter sur un gros bloc Vorbis.
    with sf.SoundFile(path, "w", sr, audio.shape[1], format="OGG", subtype="VORBIS") as f:
        for start in range(0, len(audio), sr):
            f.write(audio[start : start + sr])


def main():
    p = argparse.ArgumentParser(description="Transforme une musique en notes a taper.")
    p.add_argument("musique", type=Path)
    p.add_argument("--ecart", type=float, default=0.25, help="ecart minimal entre deux notes, en s")
    p.add_argument("--densite", type=float, default=2.0, help="nombre moyen maximal de notes par s")
    p.add_argument("--syncope", type=float, default=0.3, help="bonus aux notes hors des temps (0 = aucun)")
    args = p.parse_args()

    audio, sr = librosa.load(args.musique, sr=44100, mono=False)
    audio = np.atleast_2d(audio)
    y = librosa.to_mono(audio)
    duration = len(y) / sr

    times, force = detect_onsets(y, sr)
    if len(times) == 0:
        raise SystemExit("Aucune attaque detectee dans cette musique.")
    tempo, beats = librosa.beat.beat_track(y=y, sr=sr, hop_length=HOP, units="time")
    off = off_beat(times, beats)

    score = force * (1 + args.syncope * off)
    kept = select(times, score, args.ecart, int(args.densite * duration))

    name = args.musique.stem
    songs, previews = ROOT / "songs", ROOT / "previews"
    songs.mkdir(exist_ok=True)
    previews.mkdir(exist_ok=True)

    ogg = songs / f"{name}.ogg"
    if args.musique.resolve() != ogg.resolve():
        write_ogg(ogg, audio.T, sr)
    chart = {
        "audio": ogg.name,
        "notes": [{"t": round(float(times[i]), 3), "force": round(float(force[i]), 2)} for i in kept],
    }
    (songs / f"{name}.json").write_text(json.dumps(chart, indent=1), encoding="utf-8")

    clicks = librosa.clicks(times=times[kept], sr=sr, length=len(y), click_freq=1800, click_duration=0.04)
    sf.write(previews / f"{name}.wav", np.clip(0.6 * y + 0.5 * clicks, -1, 1), sr)

    print(f"{name} : {duration:.0f} s, tempo estime {float(np.squeeze(tempo)):.0f} BPM")
    print(f"{len(times)} attaques detectees, {len(kept)} notes gardees ({len(kept) / duration:.1f}/s)")
    print(f"{100 * off[kept].mean():.0f} % des notes sont hors des temps")


if __name__ == "__main__":
    main()
