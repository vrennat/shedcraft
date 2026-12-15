#!/usr/bin/env python3
"""Fetch annotated datasets and convert them for the accuracy eval.

    scripts/eval-data.py fetch [dataset ...]
    scripts/eval-data.py convert [dataset ...]
    SHED_EVAL=<root>/eval/<dataset> swift test --filter accuracy

Data lives outside the repository, under $SHED_DATA. Pinned URLs, sizes and
checksums are in eval-data.json. Several licenses forbid commercial use or
redistribution, so keep the audio and annotations local.
"""

import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tarfile
import zipfile

MANIFEST = json.loads(pathlib.Path(__file__).with_suffix(".json").read_text())
ROOT = pathlib.Path(os.environ.get("SHED_DATA", "/Volumes/thunderbay/datasets/mir"))


def md5(path):
    digest = hashlib.md5()
    with open(path, "rb") as file:
        while block := file.read(1 << 20):
            digest.update(block)
    return digest.hexdigest()


def fetch(name):
    folder = ROOT / "downloads" / name
    folder.mkdir(parents=True, exist_ok=True)
    for entry in MANIFEST[name]["files"]:
        target = folder / entry["name"]
        if target.exists():
            continue
        partial = folder / (entry["name"] + ".part")
        # A complete partial file makes curl ask for an empty range and fail.
        if not (partial.exists() and partial.stat().st_size == entry.get("bytes")):
            subprocess.run(
                ["curl", "-fL", "--retry", "5", "-sS", "-o", partial]
                + (["-C", "-"] if "bytes" in entry else [])
                + [entry["url"]],
                check=True,
            )
        if "bytes" in entry and partial.stat().st_size != entry["bytes"]:
            sys.exit(f"{partial}: expected {entry['bytes']} bytes")
        if "md5" in entry and md5(partial) != entry["md5"]:
            sys.exit(f"{partial}: checksum mismatch, delete it and fetch again")
        partial.rename(target)
        print("fetched", name, entry["name"])


def extract(name):
    """Unpack every archive of a dataset into its own folder, once."""
    result = []
    for entry in MANIFEST[name]["files"]:
        archive = ROOT / "downloads" / name / entry["name"]
        stem = entry["name"].removesuffix(".zip").removesuffix(".tar.gz")
        folder = ROOT / "raw" / name / stem
        if not folder.exists():
            partial = folder.with_name(stem + ".part")
            shutil.rmtree(partial, ignore_errors=True)
            partial.mkdir(parents=True)
            if entry["name"].endswith(".zip"):
                with zipfile.ZipFile(archive) as z:
                    z.extractall(partial)
            else:
                with tarfile.open(archive) as t:
                    t.extractall(partial, filter="data")
            partial.rename(folder)
        result.append(folder)
    return result


def rows(path, separator=None):
    """The data rows of an ARFF, CSV, lab or beats file."""
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        line = line.strip()
        if line and line[0] not in "@#%":
            yield [f.strip().strip("'\"") for f in line.split(separator)]


def spans(starts, end):
    """(start, label) pairs as contiguous spans up to `end`."""
    stops = [start for start, _ in starts[1:]] + [end]
    return [{"start": a, "end": b, "label": x} for (a, x), b in zip(starts, stops) if b > a]


def changes(starts):
    """Drops entries that repeat the previous label."""
    return [s for i, s in enumerate(starts) if i == 0 or s[1] != starts[i - 1][1]]


def chord(label):
    """'A#maj' or 'Fmin' as a Harte label."""
    if label == "N.C.":
        return "N"
    return f"{label[:-3]}:{label[-3:]}"


def convert_aam(folders):
    files = {p.name: p for folder in folders for p in folder.rglob("*") if p.is_file()}
    for name, audio in sorted(files.items()):
        if not name.endswith(("_mix.flac", "_mix.mp3")):
            continue
        track = name.split("_")[0]
        beats = [(float(r[0]), int(r[2]), r[3]) for r in rows(files[f"{track}_beatinfo.arff"], ",")]
        # The last segment row is an "end" marker. Parts repeat their mark back to back.
        segments = list(rows(files[f"{track}_segments.arff"], ","))
        end, segments = float(segments[-1][0]), segments[:-1]
        truth = {
            "beats": [t for t, _, _ in beats],
            "downbeats": [t for t, count, _ in beats if count == 1],
            "chords": spans(changes([(t, chord(c)) for t, _, c in beats]), end),
            "keys": spans(changes([(float(r[0]), chord(r[3])) for r in segments]), end),
            "sections": spans(changes([(float(r[0]), r[1]) for r in segments]), end),
        }
        if len({r[2] for r in segments}) == 1:
            truth["tempo"] = float(segments[0][2])
        yield track, audio, truth


def index(folders):
    """Every file below the folders by name, ignoring macOS resource forks."""
    return {
        p.name: p
        for folder in folders
        for p in sorted(folder.rglob("*"))
        if p.is_file() and "__MACOSX" not in p.parts and not p.name.startswith("._")
    }


def timed(path):
    """(start, end, label) rows of a CSV with a header, as eval spans."""
    return [
        {"start": float(r[0]), "end": float(r[1]), "label": r[2]}
        for r in list(rows(path, ";"))[1:]
    ]


def beat_truth(beats):
    """Truth fields for (time, position in bar) pairs."""
    return {"beats": [t for t, _ in beats], "downbeats": [t for t, n in beats if n == 1]}


def convert_rwc(folders):
    files = index(folders)
    preprocessed = {
        kind: index(
            p for folder in folders for p in folder.rglob(f"*_preprocessed/{kind}/RWC-P")
        )
        for kind in ("beats", "chords")
    }
    for name, audio in sorted(files.items()):
        if not (name.startswith("RWC_P") and name.endswith(".wav")):
            continue
        track = audio.stem
        beats = list(rows(preprocessed["beats"][track + ".csv"], ";"))[1:]
        truth = beat_truth([(float(r[0]), int(r[1])) for r in beats])
        truth["chords"] = timed(preprocessed["chords"][track + ".csv"])
        # Chorus annotations number songs RM-P001 and count in centiseconds.
        chorus = files.get(f"RM-{track[4:]}.CHORUS.TXT")
        if chorus:
            truth["sections"] = [
                {"start": int(r[0]) / 100, "end": int(r[1]) / 100, "label": r[2]}
                for r in rows(chorus, "\t")
            ]
        yield track, audio, truth


# Listed as replicas in the BallroomAnnotations README. The first of each pair stays.
BALLROOM_REPLICAS = {
    "Albums-Chrisanne2-12",
    "Albums-Fire-09",
    "Albums-Latin_Jam2-13",
    "Media-104705",
    "Albums-AnaBelen_Veneo-15",
    "Albums-Ballroom_Magic-18",
    "Albums-Latin_Jam-13",
    "Albums-Latin_Jam-14",
    "Albums-Latin_Jam-15",
    "Albums-Latin_Jam2-14",
    "Albums-Latin_Jam2-15",
    "Media-103414",
    "Media-103415",
}


def convert_ballroom(folders):
    files = index(folders)
    for name, audio in sorted(files.items()):
        track = audio.stem
        if not name.endswith(".wav") or track in BALLROOM_REPLICAS:
            continue
        if track + ".beats" not in files:
            continue
        truth = beat_truth(
            [(float(r[0]), int(r[1])) for r in rows(files[track + ".beats"])]
        )
        if track + ".bpm" in files:
            truth["tempo"] = float(next(rows(files[track + ".bpm"]))[0])
        yield track, audio, truth


def key_label(name):
    """'Gb minor' or 'C major ionian' as "Gb:min". None for anything else."""
    words = name.split()
    modes = {"major": ("maj", "ionian"), "minor": ("min", "aeolian")}
    if len(words) not in (2, 3) or words[1] not in modes:
        return None
    mode, synonym = modes[words[1]]
    if len(words) == 3 and words[2] != synonym:
        return None
    if words[0][0] not in "ABCDEFG" or words[0][1:] not in ("", "#", "b"):
        return None
    return f"{words[0]}:{mode}"


def convert_giantsteps_key(folders):
    files = index(folders)
    for name, audio in sorted(files.items()):
        if not name.endswith(".mp3"):
            continue
        track = name.split()[0]
        entry = files.get(track + ".json")
        if not entry:
            continue
        entry = json.loads(entry.read_text())
        # Only the annotators' most confident, plain major or minor keys.
        keys = [key_label(k) for k in entry["key"]]
        if entry["confidence"] != 2 or None in keys:
            continue
        times = zip(entry["start_times"], entry["end_times"], keys, strict=True)
        yield track, audio, {"keys": [{"start": a, "end": b, "label": k} for a, b, k in times]}


def convert_schubert(folders):
    root = folders[0]
    # The extra material repeats these names, so stay inside the main folders.
    for audio in sorted(root.glob("**/01_RawData/audio_wav/*.wav")):
        name = audio.stem + ".csv"
        annotations = audio.parents[2] / "02_Annotations"
        measures = list(rows(annotations / "ann_audio_measure" / name, ";"))[1:]
        yield (
            audio.stem,
            audio,
            {
                "downbeats": [float(r[0]) for r in measures],
                "chords": timed(annotations / "ann_audio_chord" / name),
                "keys": timed(annotations / "ann_audio_localkey-ann1" / name),
                "sections": timed(annotations / "ann_audio_structure" / name),
            },
        )


CONVERTERS = {
    "tiny-aam": convert_aam,
    "aam": convert_aam,
    "rwc": convert_rwc,
    "ballroom": convert_ballroom,
    "giantsteps-key": convert_giantsteps_key,
    "schubert": convert_schubert,
}


def convert(name):
    if name not in CONVERTERS:
        print(name, "has no converter: the eval does not score it yet")
        return
    target = ROOT / "eval" / name
    partial = ROOT / "eval" / (name + ".part")
    shutil.rmtree(partial, ignore_errors=True)
    partial.mkdir(parents=True)
    count = 0
    for track, audio, truth in CONVERTERS[name](extract(name)):
        copy = partial / (track + audio.suffix.lower())
        try:
            os.link(audio, copy)
        except OSError:
            shutil.copyfile(audio, copy)
        (partial / (track + ".json")).write_text(json.dumps(truth))
        count += 1
    if count == 0:
        sys.exit(f"{name}: no annotated recordings found")
    shutil.rmtree(target, ignore_errors=True)
    partial.rename(target)
    print("converted", name, count)


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ("fetch", "convert", "extract"):
        sys.exit(__doc__)
    names = sys.argv[2:] or [n for n, d in MANIFEST.items() if d["default"]]
    unknown = [n for n in names if n not in MANIFEST]
    if unknown:
        sys.exit(f"Unknown {unknown}. Choose from {list(MANIFEST)}")
    for name in names:
        if sys.argv[1] == "fetch":
            fetch(name)
        elif sys.argv[1] == "extract":
            extract(name)
        else:
            convert(name)


if __name__ == "__main__":
    main()
