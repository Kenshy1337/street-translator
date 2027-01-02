"""Признаки голоса по кадрам. То же самое считает Core/SpeakerMeter.swift: менять только вместе."""
import numpy as np

RATE, WINDOW, HOP, MIN_LAG, MAX_LAG, BANDS = 16000, 512, 320, 40, 230, 24
SPAN = WINDOW + MAX_LAG
HANN = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(WINDOW) / WINDOW)


def bank():
    mel = lambda f: 2595 * np.log10(1 + f / 700)
    edges = 700 * (10 ** (np.linspace(mel(100), mel(7000), BANDS + 2) / 2595) - 1) * WINDOW / RATE
    k = np.arange(WINDOW // 2 + 1)
    return np.stack([np.clip(np.minimum((k - a) / (b - a), (c - k) / (c - b)), 0, None) for a, b, c in zip(edges, edges[1:], edges[2:])])


BANK = bank()


def features(x):
    """Матрица [голосовые кадры, 24 полосы + высота + чистота тона]."""
    n = (len(x) - SPAN) // HOP + 1
    if n < 1: return np.zeros((0, BANDS + 2))
    f = np.lib.stride_tricks.sliding_window_view(x, SPAN)[::HOP][:n]
    f = f - f.mean(1, keepdims=True)
    a = f[:, :WINDOW]
    corr = np.fft.irfft(np.conj(np.fft.rfft(a, 1024)) * np.fft.rfft(f, 1024), 1024)[:, :MAX_LAG + 1]
    total = np.concatenate([np.zeros((n, 1)), np.cumsum(f ** 2, 1)], 1)
    energy = total[:, WINDOW:WINDOW + MAX_LAG + 1] - total[:, :MAX_LAG + 1]
    score = corr / np.sqrt(energy[:, :1] * energy + 1e-12)
    score[:, :MIN_LAG] = 0
    peak = score.max(1)
    inner = score[:, MIN_LAG + 1:MAX_LAG]
    ok = (inner > 0.88 * peak[:, None]) & (inner >= score[:, MIN_LAG:MAX_LAG - 1]) & (inner >= score[:, MIN_LAG + 2:MAX_LAG + 1])
    lag = ok.argmax(1) + MIN_LAG + 1
    level = 10 * np.log10((a ** 2).mean(1) + 1e-10)
    top = np.zeros(n); now = -60.0
    for i, v in enumerate(level):
        now = max(v, now - 0.05); top[i] = now
    voiced = ok.any(1) & (peak > 0.7) & (level > np.maximum(-55, top - 22))
    power = np.abs(np.fft.rfft(a * HANN, WINDOW)) ** 2
    bands = np.log(power @ BANK.T + 1e-7)
    bands = (bands - bands.mean(1, keepdims=True)) / 2
    return np.concatenate([bands, 3 * np.log(RATE / lag / 160)[:, None], peak[:, None]], 1)[voiced]
