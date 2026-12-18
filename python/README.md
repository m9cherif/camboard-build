# CamBoard desktop agent

```bash
pip install -r requirements.txt
python -m camboard --selftest          # synthetic pipeline check
python -m camboard --camera 0 --mouse  # live tracking with pointer output
python -m camboard --serve              # WebSocket bridge + web app on :8080
python -m camboard --serve --bridge-only # control bridge only (no camera)
```

Flags: `--mode track|draw|erase|click|scroll`, `--serve`, `--bridge-only`, `--http-port`, `--port`, `--token`, `--dry-run`, `--headless`, `--no-ai`,
`--ollama http://127.0.0.1:11434 --ollama-model llava`, `--config settings.json`,
`--save-config settings.json`, `--record out.mp4`.

Open `http://127.0.0.1:8080/` on the same computer as the agent and paste the pairing token printed in the console. The hosted HTTPS site cannot connect to a local `ws://` bridge; use the local URL or a `wss://` proxy.

Keys: `C` calibrate, `D` detect board, `L` learn marker colour, `M` toggle mouse,
`P` pause, `S` screenshot, `K` lock, `R` stop recording, `Q` quit.
