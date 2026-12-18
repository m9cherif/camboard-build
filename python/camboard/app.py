"""CamBoard desktop agent: detection, tracking, gestures, control and bridge server."""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path
from typing import Sequence

import numpy as np

from . import __version__
from .ai import AIProvider
from .calibration import Calibration
from .config import Settings
from .control import DeviceController
from .detect import BoardDetector
from .gestures import GestureEngine
from .geometry import quad_area
from .overlay import draw_help, draw_hud, draw_marker, draw_quad
from .precision import QuadConsensus, predict_point, snap_point
from .server import BridgeServer, local_ip
from .tracker import MarkerTracker, learn_target, pick_preset

def normalized_quad(quad, width: int, height: int):
    return [[float(x) / width, float(y) / height] for x, y in quad]


def pixel_quad(quad, width: int, height: int):
    return [[float(x) * width, float(y) * height] for x, y in quad]


HELP_LINES = [
    "C calibrate  D detect  L learn color  M mouse  P pause",
    "R record  S screenshot  K lock  Q quit",
]


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="camboard", description="Camera-driven interactive projector with keyless AI board detection.")
    parser.add_argument("--camera", type=int, default=0, help="camera index")
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=720)
    parser.add_argument("--fps", type=int, default=60)
    parser.add_argument("--mode", choices=["track", "draw", "erase", "click", "scroll"], default="track")
    parser.add_argument("--mouse", action="store_true", help="emit pointer events for the host (needs pyautogui)")
    parser.add_argument("--headless", action="store_true", help="no preview window")
    parser.add_argument("--dry-run", action="store_true", help="log device actions without performing them")
    parser.add_argument("--no-ai", action="store_true", help="disable AI board seeding")
    parser.add_argument("--ollama", default="http://127.0.0.1:11434")
    parser.add_argument("--ollama-model", default="llava")
    parser.add_argument("--target", default="red", help="marker color preset")
    parser.add_argument("--calibrate", action="store_true", help="calibrate four corners on launch")
    parser.add_argument("--serve", action="store_true", help="start the WebSocket control bridge and static web server")
    parser.add_argument("--bridge-only", action="store_true", help="run the control bridge without opening the camera")
    parser.add_argument("--http-port", type=int, default=8080)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--token", default="")
    parser.add_argument("--latency-ms", type=float, default=24.0, help="motion latency compensation in ms")
    parser.add_argument("--snap", action="store_true", help="snap the mapped board point to a grid")
    parser.add_argument("--grid-size", type=float, default=0.05, help="grid step in normalized board units")
    parser.add_argument("--no-precision", action="store_true", help="disable sub-pixel refinement and adaptive filtering")
    parser.add_argument("--config", default="", help="path to a JSON settings file")
    parser.add_argument("--save-config", default="", help="write the resolved settings to this path and exit")
    parser.add_argument("--selftest", action="store_true", help="run the synthetic pipeline check and exit")
    parser.add_argument("--version", action="version", version=f"camboard {__version__}")
    return parser


def settings_from_args(args: argparse.Namespace) -> Settings:
    settings = Settings.load(args.config) if args.config else Settings()
    settings.camera = args.camera
    settings.width = args.width
    settings.height = args.height
    settings.fps = args.fps
    settings.mode = args.mode
    settings.mouse = args.mouse or settings.mouse
    settings.headless = args.headless
    settings.dry_run = args.dry_run
    settings.ai = not args.no_ai and settings.ai
    settings.ollama_base = args.ollama
    settings.ollama_model = args.ollama_model
    settings.target = args.target
    settings.serve = args.serve
    settings.bridge_only = args.bridge_only
    settings.calibrate = args.calibrate
    settings.http_port = args.http_port
    settings.latency_ms = args.latency_ms
    settings.snap = args.snap or settings.snap
    settings.grid_size = args.grid_size
    settings.precision = not args.no_precision and settings.precision
    settings.port = args.port
    settings.token = args.token or settings.token
    return settings


def synthetic_frame(width: int = 480, height: int = 360) -> tuple[np.ndarray, list[list[float]], tuple[int, int]]:
    frame = np.full((height, width, 3), 42, dtype=np.uint8)
    quad = np.array([[70, 55], [410, 48], [420, 310], [58, 320]], dtype=np.int32)
    import cv2

    cv2.fillConvexPoly(frame, quad, (245, 245, 245))
    cv2.polylines(frame, [quad], True, (60, 60, 60), 2)
    marker = (300, 180)
    cv2.circle(frame, marker, 9, (40, 40, 230), -1)
    return frame, quad.astype(float).tolist(), marker


def run_selftest() -> int:
    import cv2

    frame, quad, marker = synthetic_frame()
    detector = BoardDetector()
    detection = detector.detect(frame)
    if not detection.found or detection.quad is None:
        print("selftest: board detection failed")
        return 1
    height, width = frame.shape[:2]
    calibration = Calibration(normalized_quad(detection.quad, width, height), detection.source, detection.score)
    tracker = MarkerTracker(target=pick_preset("red"))
    result = tracker.detect(cv2.cvtColor(frame, cv2.COLOR_BGR2RGB))
    if result is None:
        print("selftest: marker tracking failed")
        return 1
    mapped = calibration.project(result["x"] / frame.shape[1], result["y"] / frame.shape[0])
    print(f"selftest: board={detection.source} score={detection.score:.2f} corners={len(detection.quad)}")
    print(f"selftest: marker=({result['x']:.1f},{result['y']:.1f}) expected={marker} confidence={result['confidence']:.2f}")
    print(f"selftest: mapped board point=({mapped[0]:.3f},{mapped[1]:.3f}) inside={calibration.is_inside_board(result['x'] / frame.shape[1], result['y'] / frame.shape[0])}")
    px, py = predict_point(0.5, 0.5, 1.0, 0.0, 20.0)
    sx, sy = snap_point(0.426, 0.611, 0.05)
    ok = (
        abs(result["x"] - marker[0]) < 8
        and abs(result["y"] - marker[1]) < 8
        and detection.score > 0.3
        and quad_area(detection.quad) > 0
        and abs(px - 0.52) < 1e-9
        and abs(sx - 0.45) < 1e-9
        and abs(sy - 0.6) < 1e-9
    )
    print(f"selftest: precision predict=({px:.3f},{py:.3f}) snap=({sx:.2f},{sy:.2f})")
    print("selftest: PASS" if ok else "selftest: FAIL")
    return 0 if ok else 1


def wait_for_bridge() -> int:
    print("Bridge-only mode active; press Ctrl+C to stop.")
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        return 0


def run_agent(settings: Settings) -> int:
    ai = None if not settings.ai else AIProvider(
        ollama_base=settings.ollama_base,
        ollama_model=settings.ollama_model,
        pollinations_base=settings.pollinations_base,
        pollinations_model=settings.pollinations_model,
        ai_order=settings.ai_order,
        nvidia_proxy=settings.nvidia_proxy,
        nvidia_model=settings.nvidia_model,
    )
    detector = BoardDetector(ai=ai)
    tracker = MarkerTracker(target=pick_preset(settings.target), min_blob=settings.min_blob)
    tracker.kalman.measurement_noise = settings.smoothing
    tracker.kalman.process_noise = settings.smoothing / 2
    calibration = Calibration.load(settings.calibration_path)
    controller = DeviceController(enabled=settings.mouse or settings.serve or settings.bridge_only, dry_run=settings.dry_run, allowlist=settings.launch_allowlist)
    gestures = GestureEngine(
        dwell_ms=settings.dwell_ms,
        right_click_ms=settings.right_click_ms,
        scroll_zone=settings.scroll_zone,
        scroll_speed=settings.scroll_speed,
        enabled=settings.mode in ("click", "scroll"),
    )

    if settings.mouse and controller.enabled:
        gestures.on_click = lambda x, y: (controller.move(x, y), controller.click("left"))
        gestures.on_right_click = lambda x, y: (controller.move(x, y), controller.click("right"))
        gestures.on_scroll = lambda dy: controller.scroll(dy)
        gestures.set_mode(settings.mode)

    bridge = None
    if settings.serve or settings.bridge_only:
        bridge = BridgeServer(controller, host=settings.host, port=settings.port, token=settings.token, static_root=Path(__file__).resolve().parents[2])
        try:
            token = bridge.start(http_port=settings.http_port if settings.serve else None)
        except RuntimeError as error:
            print(f"Bridge failed to start: {error}", file=sys.stderr)
            return 4
        print(f"CamBoard bridge on ws://127.0.0.1:{settings.port}  (LAN ws://{local_ip()}:{settings.port})")
        print(f"Pairing token: {token}")
        if settings.serve:
            print(f"Open the local web app on this computer: http://127.0.0.1:{settings.http_port}/")
        print("Keep this terminal open while using the bridge. Press Ctrl+C to stop.")
    if settings.bridge_only:
        return wait_for_bridge()

    try:
        import cv2
    except ImportError:
        if settings.serve:
            print("OpenCV is not installed; continuing with the control bridge only.", file=sys.stderr)
            return wait_for_bridge()
        print("OpenCV is required. Install with: pip install opencv-python", file=sys.stderr)
        return 2

    capture = cv2.VideoCapture(settings.camera)
    capture.set(cv2.CAP_PROP_FRAME_WIDTH, settings.width)
    capture.set(cv2.CAP_PROP_FRAME_HEIGHT, settings.height)
    capture.set(cv2.CAP_PROP_FPS, settings.fps)
    if not capture.isOpened():
        if settings.serve or settings.bridge_only:
            print(f"Could not open camera {settings.camera}; continuing with the control bridge only.", file=sys.stderr)
            return wait_for_bridge()
        print(f"Could not open camera {settings.camera}", file=sys.stderr)
        return 3

    print(f"CamBoard {__version__} — mode={settings.mode} mouse={'on' if settings.mouse else 'off'} ai={'on' if ai else 'off'}")
    print("Keys:", " | ".join(HELP_LINES))

    consensus = QuadConsensus(5)
    if settings.calibrate or not calibration.corners:
        best = None
        fh, fw = settings.height, settings.width
        for _ in range(3):
            ok, frame = capture.read()
            if not ok:
                break
            if settings.mirror:
                frame = cv2.flip(frame, 1)
            fh, fw = frame.shape[:2]
            detection = detector.detect(frame)
            if detection.found and detection.quad:
                best = detection if best is None or detection.score > best.score else best
                consensus.push(detection.quad)
        consensus_result = consensus.get()
        if best is not None and consensus_result is not None:
            width_ok = (consensus_result["corners"] if consensus_result["spread"] < 0.05 * max(fw, fh) else best.quad)
            calibration.set_from_camera_quad(normalized_quad(width_ok, fw, fh), best.source, best.score)
            calibration.save(settings.calibration_path)
            print(f"Calibrated automatically via {best.source} (score {best.score:.2f}, spread {consensus_result['spread']:.1f}px)")
        else:
            print("Board not detected automatically; press C to calibrate manually.")

    paused = False
    last_time = time.time()
    frames = 0
    fps = 0.0
    calibrating: list[list[float]] = []
    current_quad = calibration.corners
    recording_writer = None

    while True:
        ok, frame = capture.read()
        if not ok:
            break
        if settings.mirror:
            frame = cv2.flip(frame, 1)
        height, width = frame.shape[:2]
        rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
        frames += 1
        now = time.time()
        if now - last_time >= 1.0:
            fps = frames / (now - last_time)
            frames = 0
            last_time = now

        marker_point = None
        mapped_point = None
        detection = None
        if not paused:
            detection = tracker.detect(rgb)
            if detection:
                marker_point = (int(detection["x"]), int(detection["y"]))
                nx, ny = detection["x"] / width, detection["y"] / height
                if settings.precision and settings.latency_ms:
                    vx = detection["velocity"][0] / width
                    vy = detection["velocity"][1] / height
                    nx, ny = predict_point(nx, ny, vx, vy, settings.latency_ms)
                    nx = float(np.clip(nx, 0.0, 1.0))
                    ny = float(np.clip(ny, 0.0, 1.0))
                if calibration.homography:
                    bx, by = calibration.project(nx, ny)
                    if settings.snap:
                        bx, by = snap_point(bx, by, settings.grid_size)
                    mapped_point = (int(bx * width), int(by * height))
                    if settings.mouse and calibration.is_inside_board(nx, ny):
                        if settings.mode in ("click", "scroll"):
                            gestures.update((bx, by))
                        elif controller.enabled:
                            controller.move(bx, by)

        if settings.record and recording_writer is None:
            fourcc = cv2.VideoWriter_fourcc(*"mp4v")
            recording_writer = cv2.VideoWriter(settings.record, fourcc, max(fps, 12), (width, height))

        if calibrating:
            draw_quad(frame, pixel_quad(calibrating, width, height), (36, 87, 214), dashed=True)
            if len(calibrating) == 4:
                calibration.set_from_camera_quad(calibrating, "manual", 1.0)
                calibration.save(settings.calibration_path)
                current_quad = calibration.corners
                calibrating = []
                print("Calibration saved.")
        else:
            draw_quad(frame, pixel_quad(current_quad, width, height) if current_quad else None, (36, 87, 214), dashed=True)
        draw_marker(frame, marker_point, mapped_point, detection["confidence"] if detection else 0.0)
        progress = gestures.progress if settings.mode in ("click", "scroll") else 0.0
        draw_hud(frame, [
            f"CamBoard {__version__}  mode={settings.mode}  fps={fps:.0f}",
            f"calibration={'saved' if calibration.homography else 'none'}  boardsource={calibration.source or '-'}",
            f"marker={'yes' if marker_point else 'searching'}  conf={tracker.confidence:.2f}  comp={settings.latency_ms:.0f}ms  snap={'on' if settings.snap else 'off'}",
        ], progress)
        draw_help(frame, HELP_LINES)

        if recording_writer is not None:
            recording_writer.write(frame)

        if not settings.headless:
            cv2.imshow("CamBoard", frame)
            key = cv2.waitKey(1) & 0xFF
            if key in (ord("q"), 27):
                break
            if key == ord("p"):
                paused = not paused
            elif key == ord("c"):
                calibrating = []
                print("Press SPACE over each of the four corners: top-left, top-right, bottom-right, bottom-left.")
            elif key == ord("d"):
                detection = detector.detect(frame)
                if detection.found and detection.quad:
                    consensus.push(detection.quad)
                    merged = consensus.get()
                    quad_used = merged["corners"] if merged and merged["count"] >= 2 and merged["spread"] < 0.05 * max(width, height) else detection.quad
                    calibration.set_from_camera_quad(normalized_quad(quad_used, width, height), detection.source, detection.score)
                    calibration.save(settings.calibration_path)
                    current_quad = calibration.corners
                    print(f"Board detected via {detection.source} (score {detection.score:.2f})")
            elif key == ord("l"):
                if marker_point:
                    preset = learn_target(rgb, *marker_point, radius=8)
                    if preset:
                        tracker.target = preset
                        print(f"Learned marker colour (hue {preset['h']:.0f})")
            elif key == ord("m"):
                controller.enabled = not controller.enabled
                print(f"Mouse control {'on' if controller.enabled else 'off'}")
            elif key == ord("s"):
                path = controller.screenshot()
                print(f"Screenshot: {path or 'unavailable'}")
            elif key == ord("k"):
                controller.lock()
            elif key == ord("r"):
                if recording_writer is not None and settings.record:
                    recording_writer.release()
                    recording_writer = None
                    print("Recording saved.")
            elif key == 32 and calibrating is not None:
                x, y = (0.5, 0.5)
                if detection := tracker.detect(rgb):
                    x, y = detection["x"] / width, detection["y"] / height
                calibrating.append([x, y])
                print(f"Corner {len(calibrating)}/4 captured")
        else:
            time.sleep(max(0.0, 1.0 / max(settings.fps, 1) - (time.time() - now)))

    capture.release()
    if recording_writer is not None:
        recording_writer.release()
    cv2.destroyAllWindows()
    return 0


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.selftest:
        return run_selftest()
    settings = settings_from_args(args)
    if args.save_config:
        settings.save(args.save_config)
        print(f"Saved settings to {args.save_config}")
        return 0
    return run_agent(settings)


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
