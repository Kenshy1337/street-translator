"""Ставит оценки тому, что записал BenchTests. Итог: report.md и scores.json."""
import difflib, json, pathlib, re, statistics, subprocess, sys
import numpy as np, parselmouth, soundfile as sf
from sacrebleu.metrics import CHRF
from scipy.signal import resample_poly

base = pathlib.Path(sys.argv[1])
chrf = CHRF(word_order=2)
norm = lambda s: re.sub(r"[\W_]+", " ", s.lower().replace("ё", "е")).strip()
like = lambda a, b: chrf.sentence_score(norm(a), [norm(b)]).score
same = lambda a, b: 100 * difflib.SequenceMatcher(None, norm(a).replace(" ", ""), norm(b).replace(" ", ""), autojunk=False).ratio()


def pitch(x, rate):
    if len(x) < rate * 0.3: return None
    f = parselmouth.Sound(x, rate).to_pitch(pitch_floor=65, pitch_ceiling=400).selected_array["frequency"]
    f = f[f > 0]
    return float(np.median(f)) if len(f) > 15 else None


sex_of = lambda hz: "f" if hz > 160 else "m"


def assign(pieces, turns):
    """Каждому куску перевода — реплика, которую он переводит. Порядок сохраняется."""
    if not pieces: return []
    cost = np.array([[like(p["text"], t["ref"]) * len(p["text"]) for t in turns] for p in pieces])
    best, back = cost[0].copy(), []
    for i in range(1, len(pieces)):
        prev = [int(np.argmax(best[:j + 1])) for j in range(len(turns))]
        back.append(prev)
        best = np.array([best[prev[j]] + cost[i][j] for j in range(len(turns))])
    path = [int(np.argmax(best))]
    for prev in reversed(back): path.append(prev[path[-1]])
    return path[::-1]


def feminine(word):
    for a, b in [("шёл", "шла"), ("сжёг", "сожгла"), ("помог", "помогла"), ("лся", "лась")]:
        if word.endswith(a): return word[:-len(a)] + b
    return {"студентом": "студенткой"}.get(word, word + "а")


def grammar(text, groups):
    """(верный род, неверный род) для слов, которые говорящий сказал о себе."""
    words = set(norm(text).split())
    m = f = 0
    for group in groups:
        his = {norm(w) for w in group.split("|")}
        hers = {norm(feminine(w)) for w in group.split("|")}
        if words & hers: f += 1
        elif words & his: m += 1
    return m, f


def clicks(x):
    """Резкие одиночные скачки волны: слышны как щелчки и хрип."""
    d = np.abs(np.diff(x, 2))
    n = len(d) // 240 * 240
    if not n: return 0
    block = d[:n].reshape(-1, 240)
    return int(np.sum((block.max(1) > 0.08) & (block.max(1) > 25 * (np.median(block, 1) + 1e-5))))


def holes(x, rate):
    """Провалы в полную тишину на 15-400 мс, где звук оборвался на громком месте."""
    zero = np.abs(x) < 1e-4
    edge = np.flatnonzero(np.diff(np.concatenate([[0], zero.view(np.int8), [0]])))
    count = 0
    for a, b in zip(edge[::2], edge[1::2]):
        if 0.015 * rate < b - a < 0.4 * rate and a > 240:
            count += bool(np.sqrt(np.mean(x[a - 120:a] ** 2)) > 0.03)
    return count


def decode(path):
    data = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "f32le", "-ar", "24000", "-ac", "1", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(data, dtype="float32").astype("float64")


def score(folder, whisper):
    name, variant = folder.name.rsplit(".", 1)
    scene = json.loads((base / "scenes" / f"{name}.json").read_text())
    turns = scene["turns"]
    text = json.loads((folder / "text.json").read_text())
    said = "".join(m["text"] for m in text if m["kind"] == "translation")
    heard_in = "".join(m["text"] for m in text if m["kind"] == "original")
    x, rate = sf.read(folder / "heard.wav", dtype="float64")
    raw = [decode(f) for f in sorted((folder / "log").iterdir()) if "2-gemini" in f.name]
    log = (folder / "log" / "events.txt").read_text()

    segments, _ = whisper.transcribe(resample_poly(x, 2, 3).astype("float32"), language="ru", word_timestamps=True, condition_on_previous_text=False)
    heard = [w for s in segments for w in s.words if norm(w.word)]
    spoken = " ".join(w.word.strip() for w in heard).replace("Продолжение следует...", "")
    # Предложения берём из текста Gemini, а время каждого — из того, что реально прозвучало.
    pieces, flat = [], []
    for sentence in re.findall(r"[^.!?…]+[.!?…]*", said):
        if norm(sentence):
            flat += [(len(pieces), w) for w in norm(sentence).split()]
            pieces.append(dict(text=sentence.strip(), words=[]))
    match = difflib.SequenceMatcher(None, [w for _, w in flat], [norm(w.word).replace(" ", "") for w in heard], autojunk=False)
    for i, j, n in match.get_matching_blocks():
        for k in range(n): pieces[flat[i + k][0]]["words"].append(heard[j + k])
    for p in pieces:
        p["start"], p["end"] = (p["words"][0].start, p["words"][-1].end) if p["words"] else (None, None)
    owner = assign(pieces, turns)

    source, srate = sf.read(base / "scenes" / f"{name}.wav", dtype="float64")
    rows = []
    for i, t in enumerate(turns):
        mine = [p for p, o in zip(pieces, owner) if o == i]
        mine_text = " ".join(p["text"] for p in mine)
        mine = [p for p in mine if p["words"]]
        votes = [(pitch(x[int(p["start"] * rate):int(p["end"] * rate)], rate), p["end"] - p["start"]) for p in mine]
        votes = [v for v in votes if v[0]]
        good = sum(d for hz, d in votes if sex_of(hz) == t["sex"])
        src = pitch(source[int(t["start"] * srate):int(t["end"] * srate)], srate)
        m, f = grammar(mine_text, t["words"])
        rows.append(dict(sex=t["sex"], ref=t["ref"], spoken=mine_text, like=round(like(mine_text, t["ref"])),
                         source_hz=src and round(src), voice_hz=[round(v[0]) for v in votes],
                         voice_right=round(good / sum(d for _, d in votes), 2) if votes else None,
                         his=m, hers=f, delay=round(mine[0]["start"] - t["start"], 1) if mine else None))
    found = [r for r in rows if r["delay"] is not None]
    right = sum(r["hers"] if r["sex"] == "f" else r["his"] for r in rows)
    wrong = sum(r["his"] if r["sex"] == "f" else r["hers"] for r in rows)
    return dict(
        name=name, variant=variant, lang=scene["lang"], noise=scene["noise"],
        hearing=round(same(heard_in, " ".join(t["text"] for t in turns))),
        translation=round(like(said, " ".join(t["ref"] for t in turns))),
        voice_matches_text=round(same(spoken, said)),
        spoken_ratio=round(len(norm(spoken)) / max(1, len(norm(said))), 2),
        missed=len(rows) - len(found),
        voice_right=[r["voice_right"] for r in found if r["voice_right"] is not None],
        meter_right=[float(sex_of(r["source_hz"]) == r["sex"]) for r in rows if r["source_hz"]],
        foreign=sum(bool(re.search(r"[a-z]{3,} [a-z]{3,}", r["spoken"].lower())) for r in rows), lost=sum(r["like"] < 18 for r in rows), total=len(rows),
        gender_right=right, gender_wrong=wrong,
        delay=statistics.median([r["delay"] for r in found]) if found else None,
        holes=holes(x, rate), clicks=clicks(x), raw_holes=sum(holes(r, 24000) for r in raw), raw_clicks=sum(clicks(r) for r in raw), clipped=int(np.sum(np.abs(x) > 0.995)),
        underruns=log.count("ОБРЫВ"), reconnects=log.count("соединение закрыто"),
        text=said, original=heard_in, turns=rows)


if __name__ == "__main__":
    from faster_whisper import WhisperModel
    whisper = WhisperModel("large-v3-turbo", compute_type="int8")
    out = []
    for folder in sorted((base / "results").iterdir()):
        if (folder / "text.json").exists():
            out.append(score(folder, whisper))
            r = out[-1]
            print("SCORE", r["name"], r["variant"], {k: v for k, v in r.items() if not isinstance(v, (str, list)) or k == "voice_right"}, flush=True)
    (base / "scores.json").write_text(json.dumps(out, ensure_ascii=False, indent=1))

    mean = lambda v: f"{100 * sum(v) / len(v):.0f}%" if v else "–"
    lines = ["| вариант | сцен | слух | перевод | голос=текст | голос того пола | род верный | реплик потеряно | не на русском | не прозвучало | задержка, с | провалы (у Gemini) | щелчки (у Gemini) | обрывы |", "|" + "---|" * 14]
    for variant in sorted({r["variant"] for r in out}):
        rs = [r for r in out if r["variant"] == variant]
        avg = lambda k: f"{statistics.mean(r[k] for r in rs if r[k] is not None):.0f}"
        g, b = sum(r["gender_right"] for r in rs), sum(r["gender_wrong"] for r in rs)
        lines.append(f"| {variant} | {len(rs)} | {avg('hearing')} | {avg('translation')} | {avg('voice_matches_text')} | {mean([v for r in rs for v in r['voice_right']])} | {g}/{g + b} | {sum(r['lost'] for r in rs)}/{sum(r['total'] for r in rs)} | {sum(r['foreign'] for r in rs)} | {sum(r['missed'] for r in rs)} | {statistics.mean(r['delay'] for r in rs if r['delay'] is not None):.1f} | {sum(r['holes'] for r in rs)} ({sum(r['raw_holes'] for r in rs)}) | {sum(r['clicks'] for r in rs)} ({sum(r['raw_clicks'] for r in rs)}) | {sum(r['underruns'] for r in rs)} |")
    lines += ["", "Сам измеритель пола на исходных голосах: " + mean([v for r in out for v in r["meter_right"]])]
    (base / "report.md").write_text("\n".join(lines))
    print("\n".join(lines))
