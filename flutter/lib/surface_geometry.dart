import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'homography.dart';
import 'surface_profile.dart';

/// Separates image coordinates from calibrated surface coordinates.
///
/// A single RGB view cannot provide a metric fingertip-to-plane distance. This
/// object therefore exposes a surface-relative observation and an explicit
/// "distance unavailable" status rather than inventing metres or millimetres.
class SurfaceObservation {
  const SurfaceObservation({
    required this.valid,
    required this.inside,
    required this.surfacePoint,
    required this.edgeMargin,
    required this.calibrationQuality,
    required this.perspectiveConfidence,
    required this.distanceAvailable,
    required this.distanceStatus,
  });

  final bool valid;
  final bool inside;
  final Offset? surfacePoint;
  final double edgeMargin;
  final double calibrationQuality;
  final double perspectiveConfidence;
  final bool distanceAvailable;
  final String distanceStatus;
}

class SurfaceGeometry {
  SurfaceGeometry({
    required List<Offset> corners,
    required this.mode,
    required this.type,
    required this.cameraWidth,
    required this.cameraHeight,
    required this.cameraId,
  })  : corners = corners.length == 4 ? orderQuad(corners) : const <Offset>[],
        homography = corners.length == 4
            ? Homography.fromQuads(orderQuad(corners), <Offset>[
                const Offset(0, 0),
                const Offset(1, 0),
                const Offset(1, 1),
                const Offset(0, 1),
              ])
            : null;

  final List<Offset> corners;
  final SurfaceMode mode;
  final SurfaceType type;
  final int cameraWidth;
  final int cameraHeight;
  final String cameraId;
  final Homography? homography;

  bool get valid => homography != null && corners.length == 4;

  double get quality => calibrationQuality(corners);

  Offset? toSurface(Offset imagePoint) {
    final h = homography;
    if (h == null) return null;
    return h.apply(imagePoint);
  }

  Offset? toImage(Offset surfacePoint) {
    final h = homography;
    if (h == null) return null;
    return h.invert().apply(surfacePoint);
  }

  SurfaceObservation observe(Offset? imagePoint) {
    final h = homography;
    if (!valid || h == null || imagePoint == null) {
      return SurfaceObservation(
        valid: valid,
        inside: false,
        surfacePoint: null,
        edgeMargin: 0,
        calibrationQuality: quality,
        perspectiveConfidence: 0,
        distanceAvailable: false,
        distanceStatus: 'No calibrated surface point',
      );
    }
    final point = h.apply(imagePoint);
    final inside = point.dx >= 0 && point.dx <= 1 && point.dy >= 0 && point.dy <= 1;
    final margin = inside ? math.min(math.min(point.dx, 1 - point.dx), math.min(point.dy, 1 - point.dy)) : 0.0;
    final perspective = _perspectiveConfidence();
    return SurfaceObservation(
      valid: true,
      inside: inside,
      surfacePoint: point,
      edgeMargin: margin,
      calibrationQuality: quality,
      perspectiveConfidence: perspective,
      distanceAvailable: false,
      distanceStatus: 'Unavailable from one RGB view; using surface mapping and multi-cue evidence',
    );
  }

  /// Geometric reliability only. It measures how well the calibration quad is
  /// conditioned, not whether a finger is touching.
  double _perspectiveConfidence() {
    if (corners.length != 4) return 0;
    final top = (corners[1] - corners[0]).distance;
    final bottom = (corners[2] - corners[3]).distance;
    final left = (corners[3] - corners[0]).distance;
    final right = (corners[2] - corners[1]).distance;
    if (top < 1e-6 || bottom < 1e-6 || left < 1e-6 || right < 1e-6) return 0;
    final horizontal = math.min(top, bottom) / math.max(top, bottom);
    final vertical = math.min(left, right) / math.max(left, right);
    final sideBalance = ((horizontal + vertical) / 2).clamp(0.0, 1.0).toDouble();
    return (quality * sideBalance).clamp(0.0, 1.0).toDouble();
  }
}
