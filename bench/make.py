"""Готовит сцены: WAV 16 кГц + JSON, где известно, кто, когда и что сказал.

1. Живые люди: FLEURS (Google, CC BY 4.0), реплики мужчин и женщин по очереди, эталон на русском.
2. Сценки от первого лица (bench/dialogs.json), озвучены открытой моделью Kokoro (Apache 2.0).
"""
import io, json, pathlib, random, sys, tarfile, urllib.request
import numpy as np, soundfile as sf
from math import gcd
from scipy.signal import resample_poly

RATE = 16000
HF = "https://huggingface.co/datasets/google/fleurs/resolve/main/data/"
HERE = pathlib.Path(__file__).parent


def rows(lang, split):
    text = urllib.request.urlopen(f"{HF}{lang}/{split}.tsv", timeout=60).read().decode()
    for line in text.splitlines():
        p = line.split("\t")
        if len(p) >= 7:
            yield dict(split=split, id=p[0], file=p[1], text=p[2], n=int(p[5]), sex=p[6].strip().lower()[:1])


def level(x, db=-22):
    return x * (10 ** (db / 20) / (np.sqrt(np.mean(x ** 2)) + 1e-9))


def trim(x):
    loud = np.where(np.abs(x) > 0.02 * np.abs(x).max())[0]
    return x[max(0, loud[0] - 800):loud[-1] + 1600]


def noise(kind, n, rng):
    t = np.arange(n) / RATE
    if kind == "music":  # аккорды с ударными
        out = np.zeros(n)
        for i in range(0, n, RATE // 2):
            s = np.arange(min(RATE // 2, n - i)) / RATE
            for f in [(220, 277, 330), (196, 247, 294), (175, 220, 262), (196, 247, 330)][(i // (2 * RATE)) % 4]:
                out[i:i + len(s)] += np.sin(2 * np.pi * f * s) * np.exp(-3 * s)
            out[i:i + len(s)] += rng.normal(0, 1.5, len(s)) * np.exp(-40 * s)
        return level(out, -36)
    spectrum = np.fft.rfft(rng.normal(0, 1, n))  # улица: гул с шумом проезжающих машин
    f = np.fft.rfftfreq(n, 1 / RATE)
    hum = np.fft.irfft(spectrum / np.maximum(f, 40) ** 0.8, n)
    return level(hum * (1 + 0.7 * np.sin(2 * np.pi * t / 7)), -36)


def save(out, name, lang, parts, gap, kind, rng):
    """parts: [(звук, пол, текст, эталон, слова)]"""
    audio, turns, at = [np.zeros(RATE)], [], RATE
    for x, sex, text, ref, words in parts:
        x = level(trim(x))
        turns.append(dict(start=at / RATE, end=(at + len(x)) / RATE, sex=sex, text=text, ref=ref, words=words))
        pause = np.zeros(int(RATE * gap * rng.uniform(0.8, 1.2)))
        audio += [x, pause]
        at += len(x) + len(pause)
    audio = np.concatenate(audio)
    audio = audio + (noise(kind, len(audio), rng) if kind else rng.normal(0, 0.0005, len(audio)))
    sf.write(out / f"{name}.wav", np.clip(audio, -1, 1), RATE, subtype="PCM_16")
    (out / f"{name}.json").write_text(json.dumps(dict(lang=lang, noise=kind, turns=turns), ensure_ascii=False, indent=1))
    print("SCENE", name, round(len(audio) / RATE), "с")


def fleurs(out, langs, per_lang):
    splits = ["test", "dev", "train"]
    russian = {r["id"]: r["text"] for split in splits for r in rows("ru_ru", split)}
    for lang in langs:
        rng = np.random.default_rng(7)
        pick = random.Random(7)
        pool = dict(m=[], f=[])
        for split in splits:  # в некоторых языках в test голоса только одного пола
            if min(len({r["id"] for r in v}) for v in pool.values()) >= 6 * per_lang: break
            for r in rows(lang, split):
                if r["sex"] in pool and r["id"] in russian and 3 * RATE < r["n"] < 9 * RATE: pool[r["sex"]].append(r)
        plan, used = [], set()
        for k in range(per_lang):
            scene = []
            for i in range(6):
                free = [r for r in pool["fm"[(i + k) % 2]] if r["id"] not in used]
                if not free: break
                r = pick.choice(free); used.add(r["id"]); scene.append(r)
            if len(scene) >= 4: plan.append(scene)
        if not plan:
            print("SKIP", lang, {s: len(v) for s, v in pool.items()}); continue
        sounds = {}
        for split in splits:
            need = {r["file"] for s in plan for r in s if r["split"] == split}
            if not need: continue
            with urllib.request.urlopen(f"{HF}{lang}/audio/{split}.tar.gz", timeout=120) as web, tarfile.open(fileobj=web, mode="r|gz") as tar:
                for m in tar:
                    name = m.name.rsplit("/", 1)[-1]
                    if name in need:
                        x, rate = sf.read(io.BytesIO(tar.extractfile(m).read()), dtype="float64")
                        assert rate == RATE and x.ndim == 1
                        sounds[name] = x
                        need.discard(name)
                        if not need: break
        for k, scene in enumerate(plan):
            kind = [None, "street", "music"][k % 3]
            save(out, f"live-{lang}-{k}", lang, [(sounds[r["file"]], r["sex"], r["text"], russian[r["id"]], []) for r in scene], 0.5, kind, rng)


def dialogs(out):
    from kokoro import KPipeline
    pipes = {}
    for d in json.loads((HERE / "dialogs.json").read_text()):
        parts = []
        for sex, text, ref, words in d["turns"]:
            voice = d["voices"][sex]
            if voice[0] not in pipes: pipes[voice[0]] = KPipeline(lang_code=voice[0])
            x = np.concatenate([np.asarray(r.audio) for r in pipes[voice[0]](text, voice=voice)]).astype("float64")
            parts.append((resample_poly(x, 2, 3), sex, text, ref, words))
        save(out, f"play-{d['name']}", d["lang"], parts, d["gap"], d.get("noise"), np.random.default_rng(7))
        for sex in "fm":  # те же реплики, но говорит только один
            save(out, f"solo-{sex}-{d['name']}", d["lang"], [p for p in parts if p[1] == sex], 1.5, d.get("noise"), np.random.default_rng(7))


if __name__ == "__main__":
    out = pathlib.Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
    dialogs(out)
    fleurs(out, sys.argv[2].split(","), int(sys.argv[3]))
