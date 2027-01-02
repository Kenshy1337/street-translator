"""Время каждого слова в записях Gemini."""
import json, pathlib, re, subprocess, sys
import numpy as np
from faster_whisper import WhisperModel
whisper = WhisperModel("large-v3-turbo", compute_type="int8")
for f in sorted(pathlib.Path(sys.argv[1]).glob("*.m4a")):
    if not re.search(sys.argv[2], f.stem): continue
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(f), "-f", "f32le", "-ar", "16000", "-ac", "1", "-"], capture_output=True, check=True).stdout
    segments, _ = whisper.transcribe(np.frombuffer(raw, dtype="float32"), language="ru", word_timestamps=True, condition_on_previous_text=False)
    f.with_suffix(".words.json").write_text(json.dumps([[w.word.strip(), round(w.start, 2), round(w.end, 2)] for s in segments for w in s.words], ensure_ascii=False))
    print("WORDS", f.stem, flush=True)
