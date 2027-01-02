"""Записывает сырые ответы Gemini на сцены, которые он слышит целиком: когда какой текст и звук пришёл, сколько токенов ушло."""
import asyncio, base64, json, os, pathlib, subprocess, sys, time
import numpy as np, soundfile as sf, websockets

URL = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
MODEL = "gemini-4-live-translate"
A = lambda who, forms, own: f"The speaker is {who}. {own} with {forms} grammatical forms."
B = lambda forms, who: f"Whoever is speaking, translate everything they say about themselves with {forms} grammatical forms, as if {who} were speaking."
CONFIGS = {
    **{f"man{v}": (v, B("masculine", "a man")) for v in ["Orus", "Puck", "Fenrir", "Iapetus", "Algenib", "Enceladus", "Charon"]},
    **{f"woman{v}": (v, B("feminine", "a woman")) for v in ["Kore", "Aoede", "Leda"]},
    "plain": (None, None),
    "womanA": ("Kore", A("a woman", "feminine", "She refers to herself")),
    "manA": ("Charon", A("a man", "masculine", "He refers to himself")),
    "womanB": ("Kore", B("feminine", "a woman")),
    "manB": ("Enceladus", B("masculine", "a man")),
}


async def record(scene, config, out):
    voice, hint = CONFIGS[config]
    generation = {"responseModalities": ["AUDIO"], "translationConfig": {"targetLanguageCode": "ru", "echoTargetLanguage": False}}
    if voice: generation["speechConfig"] = {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": voice}}}
    setup = {"model": f"models/{MODEL}", "generationConfig": generation, "inputAudioTranscription": {}, "outputAudioTranscription": {}}
    if hint: setup["systemInstruction"] = {"parts": [{"text": hint}]}
    x, _ = sf.read(scene, dtype="int16")
    x = np.concatenate([x, np.random.default_rng(1).integers(-4, 4, 16000 * 12, dtype="int16")])
    events, audio, sent = [], [], 0
    # Когда какой кусочек уходит. С GATE=1 — как в приложении: начало речи пачкой, в конце пауза без отправки и снова речь.
    plan = [(i / 16000, x[i:i + 1600]) for i in range(0, len(x), 1600)]
    if os.environ.get("GATE"):
        end = len(x) // 1600 - 120 + 55
        plan = [(max(t, 1.3), c) for t, c in plan[:end]]
        later = end * 0.1 + 6
        plan += [(later + max(i * 0.1, 1.3), x[i * 1600:(i + 1) * 1600]) for i in range(min(200, end))]
    async with websockets.connect(URL, additional_headers={"x-goog-api-key": os.environ["GEMINI_API_KEY"]}, max_size=None) as ws:
        await ws.send(json.dumps({"setup": setup}))
        first = json.loads(await asyncio.wait_for(ws.recv(), 20))
        assert "setupComplete" in first, first
        start = time.monotonic()

        async def listen():
            nonlocal sent
            async for raw in ws:
                m, t = json.loads(raw), round(time.monotonic() - start, 3)
                if "usageMetadata" in m: events.append([t, "usage", m["usageMetadata"]])
                c = m.get("serverContent", {})
                for key, kind in [("inputTranscription", "original"), ("outputTranscription", "translation")]:
                    part = c.get(key) or {}
                    if part.get("languageCode"): events.append([t, kind + "Language", part["languageCode"]])
                    if part.get("text"): events.append([t, kind, part["text"]])
                for part in (c.get("modelTurn") or {}).get("parts", []):
                    if "inlineData" in part:
                        pcm = np.frombuffer(base64.b64decode(part["inlineData"]["data"]), dtype="<i2")
                        events.append([t, "audio", len(pcm), round(sent, 1)]); audio.append(pcm)
                for key in c:
                    if key not in ("inputTranscription", "outputTranscription", "modelTurn"): events.append([t, key, c[key]])

        ear = asyncio.create_task(listen())
        for when, chunk in plan:
            await asyncio.sleep(max(0, start + when - time.monotonic()))
            if ear.done(): ear.result(); break
            await ws.send(json.dumps({"realtimeInput": {"audio": {"data": base64.b64encode(chunk.tobytes()).decode(), "mimeType": "audio/pcm;rate=16000"}}}))
            sent += 0.1
        ear.cancel()
    name = f"{scene.stem}.{config}"
    (out / f"{name}.json").write_text(json.dumps(events, ensure_ascii=False))
    sf.write(out / f"{name}.wav", np.concatenate(audio), 24000, subtype="PCM_16")
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", out / f"{name}.wav", "-c:a", "aac", "-b:a", "64k", out / f"{name}.m4a"], check=True)
    (out / f"{name}.wav").unlink()
    print("RECORD", name, "ok", flush=True)


async def main():
    scenes, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    limit = asyncio.Semaphore(int(sys.argv[4]))

    async def job(scene, config):
        async with limit:
            for attempt in range(3):
                try: return await record(scene, config, out)
                except Exception as e:
                    print("RECORD", scene.stem, config, "FAILED", type(e).__name__, str(e)[:200], flush=True)
                    await asyncio.sleep(20)

    await asyncio.gather(*[job(s, c) for s in sorted(scenes.glob("*.wav")) for c in sys.argv[3].split(",")])


asyncio.run(main())
