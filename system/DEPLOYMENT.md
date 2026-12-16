# Projector-ready deployment

Place the camera above or beside the projector so the whole board is visible. Use a bright red/orange capped pen or an IR LED pen. Keep the camera fixed after calibration and avoid direct sunlight on the board.

## Coordinate contract
Every implementation produces a normalized point `(x, y)` in 0..1 after four-point calibration. Corners are captured in order: top-left, top-right, bottom-right, bottom-left. The desktop agent converts this point to screen coordinates and can emit pointer events through the bridge.

## Recommended physical setup
1. Project the laptop screen onto a matte whiteboard.
2. Open CamBoard (web, Flutter, or the Python agent) and grant camera permission.
3. Run Detect board, or Calibrate and touch the four projected corners with the marker.
4. Select Track, Draw, Erase, Click, or Scroll.
5. Keep the camera preview visible on the teacher laptop and use the projector as the board surface.

## Device control bridge
Start the agent with `python -m camboard --serve --mouse` (optionally `--token <secret>`; without a token the agent prints one). Point the client at `ws://<host>:8080/ws` and send:

```json
{"type":"cmd","id":1,"action":"pointer.move","args":{"x":0.42,"y":0.61}}
```

The agent replies `ack` or `error` with the same `id`. Actions are allowlisted: pointer, keyboard, media, volume, brightness, screenshot, clipboard, notify, window, screen.info, lock, and `launch` for allowlisted apps only. Use `--dry-run` to validate wiring without touching the OS. Press `M` to toggle real mouse output.

## Flutter app
Use the settings sheet to set the Ollama base URL/model (keyless, local) and the bridge URL + pairing token, then Save and connect. Detected board corners, ink, and settings persist through SharedPreferences.

## Safety and privacy
Processing is local by default. Do not enable remote streaming without an explicit privacy review. Host control requires OS permission and is opt-in; keep the token private and prefer localhost or a trusted LAN.

## Verification
```bash
cd web && npm test
cd python && python3 -m unittest discover -s tests -t .
cd flutter && flutter analyze && flutter test
```
