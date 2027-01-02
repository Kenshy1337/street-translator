"""Большая модель, по которой размечаем пол: в самой FLEURS разметка местами неверная."""
import numpy as np, torch
from transformers import AutoFeatureExtractor, Wav2Vec2ForSequenceClassification

NAME = "alefiury/wav2vec2-large-xlsr-53-gender-recognition-librispeech"
extract = AutoFeatureExtractor.from_pretrained(NAME)
model = Wav2Vec2ForSequenceClassification.from_pretrained(NAME).eval()
female = [i for i, n in model.config.id2label.items() if n.lower().startswith("f")][0]


def sex(x, rate=16000):
    """'f', 'm' или None, если уверенности нет."""
    x = x[len(x) // 5:][:rate * 4].astype("float32")
    with torch.no_grad():
        p = model(**extract(x, sampling_rate=rate, return_tensors="pt")).logits.softmax(-1)[0, int(female)].item()
    return "f" if p > 0.95 else "m" if p < 0.05 else None
