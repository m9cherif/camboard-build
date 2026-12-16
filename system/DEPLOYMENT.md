# Projector-ready deployment

Place the camera above or beside the projector so the full projected board is visible. Use a bright red/orange capped pen or an IR LED pen. Keep the camera fixed after calibration and avoid direct sunlight on the board.

## Coordinate contract
Every implementation produces a normalized point `(x, y)` in the range 0..1 after four-point calibration. The corners are captured in order: top-left, top-right, bottom-right, bottom-left. The desktop adapter converts this point to screen coordinates and can emit mouse movement/click events.

## Recommended physical setup
1. Project the laptop screen onto a matte whiteboard.
2. Open CamBoard and grant camera permission.
3. Press Recalibrate and touch the four projected corners with the marker.
4. Select Track for pointer-only mode, Draw for annotation mode, or Click for input mapping.
5. For a classroom demo, keep the camera preview visible on the teacher laptop and use the projector as the board surface.

## Safety and privacy
Processing is local by default. Do not enable remote streaming without an explicit privacy review. Mouse injection requires OS-level permission and should be opt-in.
