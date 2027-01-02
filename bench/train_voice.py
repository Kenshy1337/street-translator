"""Учит крошечную сеть отличать женский голос от мужского. Данные: FLEURS (Google, CC BY 4.0)."""
import io, pathlib, sys, tarfile, urllib.request
import numpy as np, soundfile as sf, torch
from scipy.signal import resample_poly
import teacher
from make import HF, RATE, level, noise, rows
from voice import BANDS, features

TRAIN = "en_us fr_fr es_419 it_it pl_pl cmn_hans_cn ko_kr de_de uk_ua tr_tr ka_ge ar_eg nl_nl sv_se vi_vn".split()
HELD = "ja_jp pt_br hi_in".split()
rng = np.random.default_rng(3)


def load(lang, per_sex):
    """Записи dev; пол ставит большая модель."""
    found, left, agree, seen = [], dict(m=per_sex, f=per_sex), [], 0
    info = {r["file"]: r for split in ["dev"] for r in rows(lang, split)}
    with urllib.request.urlopen(f"{HF}{lang}/audio/dev.tar.gz", timeout=120) as web, tarfile.open(fileobj=web, mode="r|gz") as tar:
        for m in tar:
            r = info.get(m.name.rsplit("/", 1)[-1])
            if not r or r["n"] < 4 * RATE: continue
            if max(left.values()) <= 0 or seen >= per_sex * 5: break
            x, _ = sf.read(io.BytesIO(tar.extractfile(m).read()), dtype="float64")
            seen += 1
            who = teacher.sex(level(x))
            if not who: continue
            agree.append(who == r["sex"])
            if who != r["sex"]: continue  # верим, только когда обе разметки совпали
            if left[who] <= 0: continue
            left[who] -= 1
            found.append((x[:RATE * 8], who))
    print("DATA", lang, {k: per_sex - v for k, v in left.items()}, f"разметка FLEURS верна в {100 * np.mean(agree):.0f}%", flush=True)
    return found


def spoil(x):
    """Разные микрофоны, шум и музыка под голосом."""
    x = level(x, rng.uniform(-34, -16))
    s = np.fft.rfft(x); f = np.fft.rfftfreq(len(x), 1 / RATE)
    tilt = rng.normal(0, 3) * np.log2(np.clip(f, 100, 8000) / 1000)
    bump = rng.normal(0, 4) * np.exp(-(np.log2(np.clip(f, 50, 8000) / rng.uniform(200, 5000)) ** 2))
    x = np.fft.irfft(s * 10 ** ((tilt + bump) / 20), len(x))
    kind = [None, None, "street", "music"][rng.integers(4)]
    if kind: x = x + level(noise(kind, len(x), rng), 20 * np.log10(np.sqrt(np.mean(x ** 2)) + 1e-9) - rng.uniform(8, 25))
    return x


def table(langs, per_sex, copies):
    X, y, groups = [], [], []
    for lang in langs:
        for x, sex in load(lang, per_sex):
            for c in range(copies):
                f = features(spoil(x) if c else x)
                if len(f) > 20: X.append(f); y.append(sex == "f"); groups.append(lang)
    return X, y, groups


X, y, _ = table(TRAIN, 45, 4)
V, z, g = table(HELD, 40, 2)
A = torch.tensor(np.concatenate(X), dtype=torch.float32)
B = torch.tensor(np.concatenate([np.full(len(f), float(s)) for f, s in zip(X, y)]), dtype=torch.float32)
print("FRAMES", A.shape, float(B.mean()))
net = torch.nn.Sequential(torch.nn.Linear(BANDS + 2, 32), torch.nn.ReLU(), torch.nn.Linear(32, 16), torch.nn.ReLU(), torch.nn.Linear(16, 1))
opt = torch.optim.AdamW(net.parameters(), 2e-3, weight_decay=1e-3)
weight = torch.where(B > 0.5, 0.5 / B.mean(), 0.5 / (1 - B.mean()))
epochs = 14
for epoch in range(epochs):
    for group in opt.param_groups: group["lr"] = 2e-3 * (1 - epoch / epochs) + 1e-5
    order = torch.randperm(len(A))
    for i in range(0, len(A), 1024):
        k = order[i:i + 1024]
        loss = torch.nn.functional.binary_cross_entropy_with_logits(net(A[k])[:, 0], B[k], weight=weight[k])
        opt.zero_grad(); loss.backward(); opt.step()

with torch.no_grad():
    logits = [net(torch.tensor(f, dtype=torch.float32))[:, 0].clamp(-4, 4).numpy() for f in V]
for frames in [4, 8, 12, 20, 40, 80]:
    for lang in HELD:
        hit = [np.mean((np.convolve(l, np.ones(frames) / frames, "valid") > 0) == s) for l, s, q in zip(logits, z, g) if len(l) >= frames and q == lang]
        pitch = [np.mean(np.array([np.median(f[i:i + frames, BANDS]) > 0 for i in range(0, len(f) - frames + 1, 3)]) == s) for f, s, q in zip(V, z, g) if len(f) >= frames and q == lang]
        print("RESULT", f"{frames * 20} мс", lang, f"сеть {100 * np.mean(hit):.1f}%  высота {100 * np.mean(pitch):.1f}%")

# Проверочный сигнал: Swift должен получить те же числа.
t = np.arange(RATE) / RATE
def probe(f0, formant): return sum(np.sin(2 * np.pi * f0 * k * t) / (1 + ((f0 * k - formant) / 400) ** 2) for k in range(1, int(7000 / f0))) * 0.1
checks = []
for f0, formant in [(110, 500), (210, 750)]:
    f = features(probe(f0, formant))
    with torch.no_grad(): checks.append((f0, formant, len(f), float(net(torch.tensor(f, dtype=torch.float32))[:, 0].clamp(-4, 4).mean())))
print("CHECK", checks)
rows_ = lambda w: "[" + ", ".join(f"{v:.4g}" for v in w.detach().numpy().ravel()) + "]"
layers = [net[0], net[2], net[4]]
text = "// Создано bench/train_voice.py, руками не править.\nenum SpeakerWeights {\n"
for i, l in enumerate(layers): text += f"    static let w{i}: [Float] = {rows_(l.weight)}\n    static let b{i}: [Float] = {rows_(l.bias)}\n"
text += "    /// Высота, форманта, число кадров и ответ сети для проверки.\n    static let checks: [(pitch: Double, formant: Double, frames: Int, answer: Float)] = [" + ", ".join(f"({a}, {b}, {c}, {d:.4f})" for a, b, c, d in checks) + "]\n}\n"
pathlib.Path(sys.argv[1]).write_text(text)
