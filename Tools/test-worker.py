"""Three requests in one worker with sparse synthesized speech. No microphone or network."""
import json, os, subprocess, tempfile, time, wave
from pathlib import Path
root = Path(__file__).resolve().parents[1]
binary = Path(os.environ.get("VOXCRIBE_DIST", root / "dist")) / "VoXcribe.app/Contents/MacOS/VoXcribe"
models = Path.home()/"Library/Application Support/VoXcribe/Models"
with tempfile.TemporaryDirectory() as scratch:
    speech = Path(scratch)/'speech.wav'
    audio = Path(scratch)/'Проверка.wav'
    subprocess.run(['say','-v','Milena','--data-format=LEI16@16000','-o',str(speech),
                    'Сегодня проверяем запись. Встреча состоится в пятницу.'],check=True)
    with wave.open(str(speech),'rb') as inp, wave.open(str(audio),'wb') as out:
        out.setparams(inp.getparams())
        assert inp.getframerate()==16000 and inp.getnchannels()==1
        raw = inp.readframes(inp.getnframes())
        for _ in range(2):
            out.writeframes(bytes(32000*7))
            out.writeframes(raw)
    for model, directory in [('giga','GigaAM'),('whisper','WhisperTurbo'),('whisper-large-v3','WhisperLargeV3')]:
        if not (models/directory).is_dir(): continue
        with subprocess.Popen([str(binary),'--asr-server'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as p:
            try:
                for mode in ('full','vad','vad'):
                    t = time.monotonic()
                    print(json.dumps(['VoXcribe','--asr',str(audio),'0',model,'ru',mode]),file=p.stdin,flush=True)
                    words = []
                    ready = None
                    for line in p.stdout:
                        if not line.startswith('{'): continue
                        msg = json.loads(line)
                        assert not msg.get('error'), msg
                        if ready is None: ready=time.monotonic()-t
                        if 'chunk' in msg:
                            words += [(w['time'],w['text']) for w in msg['chunk'].get('words',[])]
                        if msg.get('done'): break
                    print(model,mode,round(ready,3),round(time.monotonic()-t,3),len(words),words[:1],words[-1:],flush=True)
                    assert words and min(x[0] for x in words)<13 and max(x[0] for x in words)>15
                    assert sum('пятниц' in w.lower() for _,w in words) == 2
            finally:
                p.stdin.close()
                p.wait(timeout=15)
            assert p.returncode == 0
