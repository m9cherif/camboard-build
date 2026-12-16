# CamBoard desktop agent

```bash
pip install -r requirements.txt
python -m camboard --selftest          # synthetic pipeline check
python -m camboard --camera 0 --mouse  # live tracking with pointer output
python -m camboard --serve --mouse     # WebSocket bridge + web app on :8080
```

Flags: `--mode track|draw|erase|click|scroll`, `--dry-run`, `--headless`, `--no-ai`,
`--ollama http://127.0.0.1:11434 --ollama-model llava`, `--config settings.json`,
`--save-config settings.json`, `--record out.mp4`.

Keys: `C` calibrate, `D` detect board, `L` learn marker colour, `M` toggle mouse,
`P` pause, `S` screenshot, `K` lock, `R` stop recording, `Q` quit.
