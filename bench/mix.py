"""Собеседники говорят на разных языках: женские реплики из одной сцены, мужские из другой."""
import json, pathlib, sys
import numpy as np, soundfile as sf

live = pathlib.Path(sys.argv[1])
for a, b in [("es_419", "pl_pl"), ("en_us", "ko_kr")]:
    if not all((live / f"live-{x}-0.json").exists() for x in (a, b)): continue
    scenes = {s: (json.loads((live / f"live-{x}-0.json").read_text()), sf.read(live / f"live-{x}-0.wav")[0]) for s, x in [("f", a), ("m", b)]}
    audio, turns, at = [np.random.default_rng(1).normal(0, 0.0005, 16000)], [], 16000
    for i in range(6):
        scene, x = scenes["fm"[i % 2]]
        t = [t for t in scene["turns"] if t["sex"] == "fm"[i % 2]][i // 2]
        piece = x[int(t["start"] * 16000):int(t["end"] * 16000)]
        turns.append({**t, "start": at / 16000, "end": (at + len(piece)) / 16000})
        audio += [piece, np.random.default_rng(i).normal(0, 0.0005, 8000)]
        at += len(piece) + 8000
    sf.write(live / f"live-mix-{a}-{b}.wav", np.concatenate(audio), 16000, subtype="PCM_16")
    (live / f"live-mix-{a}-{b}.json").write_text(json.dumps(dict(lang="mix", noise=None, turns=turns), ensure_ascii=False))
