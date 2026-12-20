import 'dart:ui' show Offset;

import 'homography.dart';

enum SurfaceMode { verticalBoard, horizontalTable }

enum SurfaceType { white, black, unknown, projected }

SurfaceMode surfaceModeFromName(String? name) {
  return name == 'horizontalTable' ? SurfaceMode.horizontalTable : SurfaceMode.verticalBoard;
}

SurfaceType surfaceTypeFromName(String? name) {
  switch (name) {
    case 'white':
      return SurfaceType.white;
    case 'black':
      return SurfaceType.black;
    case 'projected':
      return SurfaceType.projected;
    default:
      return SurfaceType.unknown;
  }
}

String surfaceModeLabel(SurfaceMode mode) => mode == SurfaceMode.verticalBoard ? 'Vertical board' : 'Horizontal table';

String surfaceTypeLabel(SurfaceType type) {
  switch (type) {
    case SurfaceType.white:
      return 'White surface';
    case SurfaceType.black:
      return 'Black surface';
    case SurfaceType.projected:
      return 'Projected surface';
    case SurfaceType.unknown:
      return 'Other / unknown';
  }
}

/// Quality of the four-corner reference quad. It does not measure touch
/// accuracy by itself; it only tells the user whether the geometry is usable.
double calibrationQuality(List<Offset> quad) {
  if (quad.length != 4) return 0;
  final ordered = orderQuad(quad);
  final area = polygonArea(ordered);
  if (area < 0.025) return 0;
  final areaScore = (area / 0.18).clamp(0.0, 1.0).toDouble();
  final geometry = quadScore(ordered);
  return (geometry * 0.78 + areaScore * 0.22).clamp(0.0, 1.0).toDouble();
}

String calibrationGuidance(SurfaceMode mode, List<Offset> quad) {
  if (quad.length != 4) return 'Calibrate the four corners of the interactive surface.';
  final quality = calibrationQuality(quad);
  if (quality >= 0.72) {
    return 'Calibration geometry looks usable. Recalibrate if the camera or surface moves.';
  }
  if (quality >= 0.45) {
    return 'Calibration is marginal. Keep the whole surface visible and align the camera with the surface edges.';
  }
  if (mode == SurfaceMode.horizontalTable) {
    return 'Calibration is weak. For a tabletop, place the camera above and to the side so the four corners are visible.';
  }
  return 'Calibration is weak. For a vertical board, place the camera to the side with all four corners visible.';
}
