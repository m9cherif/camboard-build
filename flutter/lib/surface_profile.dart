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

/// One persisted calibration profile. Geometry quality is deliberately
/// separate from touch accuracy; it only describes how reliable the mapped
/// quadrilateral is.
class CalibrationProfile {
  const CalibrationProfile({
    required this.mode,
    required this.corners,
    required this.quality,
    required this.timestampMs,
    required this.version,
    required this.cameraWidth,
    required this.cameraHeight,
    required this.cameraId,
    required this.surfaceType,
  });

  final String mode;
  final List<Offset> corners;
  final double quality;
  final int timestampMs;
  final int version;
  final int cameraWidth;
  final int cameraHeight;
  final String cameraId;
  final String surfaceType;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mode': mode,
        'corners': corners.map((p) => <double>[p.dx, p.dy]).toList(),
        'quality': quality,
        'timestampMs': timestampMs,
        'version': version,
        'cameraWidth': cameraWidth,
        'cameraHeight': cameraHeight,
        'cameraId': cameraId,
        'surfaceType': surfaceType,
      };

  factory CalibrationProfile.fromJson(String mode, dynamic value) {
    if (value is List) {
      final corners = _corners(value);
      return CalibrationProfile(
        mode: mode,
        corners: corners,
        quality: calibrationQuality(corners),
        timestampMs: 0,
        version: 1,
        cameraWidth: 0,
        cameraHeight: 0,
        cameraId: '',
        surfaceType: 'unknown',
      );
    }
    if (value is! Map) {
      return CalibrationProfile(
        mode: mode,
        corners: const <Offset>[],
        quality: 0,
        timestampMs: 0,
        version: 1,
        cameraWidth: 0,
        cameraHeight: 0,
        cameraId: '',
        surfaceType: 'unknown',
      );
    }
    final map = Map<String, dynamic>.from(value);
    final corners = _corners(map['corners'] as List<dynamic>? ?? <dynamic>[]);
    return CalibrationProfile(
      mode: map['mode'] as String? ?? mode,
      corners: corners,
      quality: (map['quality'] as num?)?.toDouble() ?? calibrationQuality(corners),
      timestampMs: (map['timestampMs'] as num?)?.toInt() ?? 0,
      version: (map['version'] as num?)?.toInt() ?? 1,
      cameraWidth: (map['cameraWidth'] as num?)?.toInt() ?? 0,
      cameraHeight: (map['cameraHeight'] as num?)?.toInt() ?? 0,
      cameraId: map['cameraId'] as String? ?? '',
      surfaceType: map['surfaceType'] as String? ?? 'unknown',
    );
  }

  static List<Offset> _corners(List<dynamic> raw) {
    if (raw.length != 4) return const <Offset>[];
    try {
      return raw.map((p) {
        final point = p as List<dynamic>;
        return Offset((point[0] as num).toDouble(), (point[1] as num).toDouble());
      }).toList();
    } catch (_) {
      return const <Offset>[];
    }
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
