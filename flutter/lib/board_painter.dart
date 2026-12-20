import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'touch_detector.dart';

class Stroke {
  Stroke({required this.color, required this.width, required this.points, this.tool = 'pen'});

  final Color color;
  final double width;
  final List<Offset> points;
  final String tool;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'color': color.value,
        'width': width,
        'tool': tool,
        'points': points.map((p) => <double>[p.dx, p.dy]).toList(),
      };

  factory Stroke.fromJson(Map<String, dynamic> json) => Stroke(
        color: Color(json['color'] as int),
        width: (json['width'] as num).toDouble(),
        tool: json['tool'] as String? ?? 'pen',
        points: (json['points'] as List<dynamic>).map((p) => Offset(((p as List<dynamic>)[0] as num).toDouble(), (p[1] as num).toDouble())).toList(),
      );
}

class InkPainter extends CustomPainter {
  InkPainter({required this.strokes, required this.active, required this.revision, this.laser});

  final List<Stroke> strokes;
  final Stroke? active;
  final int revision;
  final Offset? laser;

  void _draw(Canvas canvas, Stroke stroke) {
    if (stroke.points.isEmpty) return;
    final tool = stroke.tool;
    final width = tool == 'highlighter' ? stroke.width * 3 : stroke.width;
    final color = tool == 'highlighter'
        ? stroke.color.withValues(alpha: 0.32)
        : tool == 'laser'
            ? const Color(0xFFFF3B30)
            : stroke.color;
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    if (tool == 'laser') {
      canvas.drawCircle(stroke.points.last, width * 2.4, Paint()..color = const Color(0x44FF3B30));
      canvas.drawCircle(stroke.points.last, width, Paint()..color = const Color(0xFFFF3B30));
      return;
    }
    if (stroke.points.length < 2) {
      canvas.drawCircle(stroke.points.first, width / 2, Paint()..color = color);
      return;
    }
    final a = stroke.points.first;
    final b = stroke.points.last;
    if (tool == 'line' || tool == 'arrow') {
      canvas.drawLine(a, b, paint);
      if (tool == 'arrow') {
        final angle = (b - a).direction;
        const wing = 0.45;
        final len = width * 3.2;
        canvas.drawLine(b, b - Offset.fromDirection(angle - wing, len), paint);
        canvas.drawLine(b, b - Offset.fromDirection(angle + wing, len), paint);
      }
      return;
    }
    if (tool == 'rect' || tool == 'ellipse') {
      final rect = Rect.fromPoints(a, b);
      if (tool == 'rect') {
        canvas.drawRect(rect, paint);
      } else {
        canvas.drawOval(rect, paint);
      }
      return;
    }
    final path = Path()..moveTo(a.dx, a.dy);
    for (var i = 1; i < stroke.points.length; i++) {
      path.lineTo(stroke.points[i].dx, stroke.points[i].dy);
    }
    canvas.drawPath(path, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final stroke in strokes) {
      _draw(canvas, stroke);
    }
    if (active != null && active!.points.isNotEmpty) _draw(canvas, active!);
    if (laser != null) {
      canvas.drawCircle(laser!, 13, Paint()..color = const Color(0x44FF3B30));
      canvas.drawCircle(laser!, 6, Paint()..color = const Color(0xFFFF3B30));
    }
  }

  @override
  bool shouldRepaint(covariant InkPainter oldDelegate) => oldDelegate.revision != revision || oldDelegate.active != active;
}

class BoardOverlayPainter extends CustomPainter {
  BoardOverlayPainter({
    required this.quad,
    required this.cornerPoints,
    required this.marker,
    required this.mapped,
    required this.calibrating,
    required this.dwellProgress,
    required this.showQuad,
    this.showGrid = false,
    this.gridSize = 0.05,
    this.touchState,
  });

  final List<Offset>? quad;
  final List<Offset> cornerPoints;
  final Offset? marker;
  final Offset? mapped;
  final bool calibrating;
  final double dwellProgress;
  final bool showQuad;
  final bool showGrid;
  final double gridSize;
  final TouchState? touchState;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = Paint()
      ..color = const Color(0xFF2457D6)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final dashed = Paint()
      ..color = const Color(0xCC2457D6)
      ..strokeWidth = 2;
    if (showGrid && gridSize > 0.001) {
      final gridPaint = Paint()
        ..color = const Color(0x222457D6)
        ..strokeWidth = 1;
      for (var x = 0.0; x <= 1.0001; x += gridSize) {
        canvas.drawLine(Offset(x * size.width, 0), Offset(x * size.width, size.height), gridPaint);
      }
      for (var y = 0.0; y <= 1.0001; y += gridSize) {
        canvas.drawLine(Offset(0, y * size.height), Offset(size.width, y * size.height), gridPaint);
      }
    }
    if (showQuad && quad != null && !calibrating) {
      final path = Path()..moveTo(quad![0].dx * size.width, quad![0].dy * size.height);
      for (var i = 1; i < 4; i++) {
        path.lineTo(quad![i].dx * size.width, quad![i].dy * size.height);
      }
      path.close();
      canvas.drawPath(path, dashed);
    }
    if (calibrating) {
      for (var i = 0; i < cornerPoints.length; i++) {
        final center = Offset(cornerPoints[i].dx * size.width, cornerPoints[i].dy * size.height);
        canvas.drawCircle(center, 12, outline);
        canvas.drawCircle(
          center,
          12,
          Paint()..color = const Color(0xFF84CC16),
        );
        final text = TextPainter(
          text: TextSpan(text: '${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
          textDirection: TextDirection.ltr,
        )..layout();
        text.paint(canvas, center - Offset(text.width / 2, text.height / 2));
      }
    }
    if (marker != null) {
      final center = Offset(mapped!.dx * size.width, mapped!.dy * size.height);
      final touching = touchState == TouchState.touch;
      final releasing = touchState == TouchState.release;
      final hover = touchState == null || touchState == TouchState.hover;
      final stateColor = touching ? const Color(0xFF16A34A) : (releasing ? const Color(0xFFF59E0B) : const Color(0xFF2457D6));
      if (touching) {
        canvas.drawCircle(center, 18, Paint()..color = const Color(0x3316A34A));
        canvas.drawCircle(
            center,
            12,
            Paint()
              ..color = stateColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3);
        canvas.drawCircle(center, 4, Paint()..color = stateColor);
      } else if (releasing) {
        canvas.drawCircle(center, 16, Paint()..color = const Color(0x33F59E0B));
        canvas.drawCircle(
            center,
            11,
            Paint()
              ..color = stateColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3);
        canvas.drawLine(
            center + const Offset(0, 6),
            center - const Offset(0, 12),
            Paint()
              ..color = stateColor
              ..strokeWidth = 2);
        canvas.drawLine(
            center - const Offset(0, 12),
            center - const Offset(6, 6),
            Paint()
              ..color = stateColor
              ..strokeWidth = 2);
        canvas.drawLine(
            center - const Offset(0, 12),
            center + const Offset(6, 6),
            Paint()
              ..color = stateColor
              ..strokeWidth = 2);
      } else if (hover) {
        canvas.drawCircle(center, 14, Paint()..color = const Color(0x222457D6));
        canvas.drawCircle(
            center,
            10,
            Paint()
              ..color = stateColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
        canvas.drawLine(
            center - const Offset(16, 0),
            center + const Offset(16, 0),
            Paint()
              ..color = stateColor
              ..strokeWidth = 1.5);
        canvas.drawLine(
            center - const Offset(0, 16),
            center + const Offset(0, 16),
            Paint()
              ..color = stateColor
              ..strokeWidth = 1.5);
      }
      if (touchState != null) {
        final label = touching ? 'TOUCH' : (releasing ? 'RELEASE' : 'HOVER');
        final text = TextPainter(
          text: TextSpan(text: label, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
          textDirection: TextDirection.ltr,
        )..layout();
        final left = (center.dx - text.width / 2 - 5).clamp(2.0, math.max(2.0, size.width - text.width - 12)).toDouble();
        final top = (center.dy + 20).clamp(2.0, math.max(2.0, size.height - text.height - 8)).toDouble();
        final pill = RRect.fromRectAndRadius(Rect.fromLTWH(left, top, text.width + 10, text.height + 4), const Radius.circular(4));
        canvas.drawRRect(pill, Paint()..color = stateColor);
        text.paint(canvas, Offset(left + 5, top + 2));
      }
      if (dwellProgress > 0) {
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: 22),
          -1.5708,
          6.2832 * dwellProgress,
          false,
          Paint()
            ..color = const Color(0xFF84CC16)
            ..strokeWidth = 3
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant BoardOverlayPainter oldDelegate) => true;
}
