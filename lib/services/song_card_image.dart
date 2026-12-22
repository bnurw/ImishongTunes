import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Builds a music-card image: song cover as the card, dark gradient at the
/// bottom, song name written over it, artist below, coral accent bar.
/// Saved as PNG in app support so a scheduled notification can use it later.
class SongCardImage {
  static Future<String?> build({
    required String imageUrl,
    required String title,
    required String subtitle,
    required String fileName,
  }) async {
    try {
      final response = await http
          .get(Uri.parse(imageUrl))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final codec = await ui.instantiateImageCodec(response.bodyBytes);
      final frame = await codec.getNextFrame();
      final cover = frame.image;

      const width = 1024.0;
      const height = 576.0;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, width, height));

      // Cover, centre-cropped to fill the card.
      final scale = (width / cover.width) > (height / cover.height)
          ? width / cover.width
          : height / cover.height;
      final dw = cover.width * scale;
      final dh = cover.height * scale;
      canvas.drawImageRect(
        cover,
        Rect.fromLTWH(0, 0, cover.width.toDouble(), cover.height.toDouble()),
        Rect.fromLTWH((width - dw) / 2, (height - dh) / 2, dw, dh),
        Paint(),
      );

      // Dark gradient for readable text over the card.
      final gradient = Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, height * 0.35),
          const Offset(0, height),
          [const Color(0x00000000), const Color(0xE6000000)],
        );
      canvas.drawRect(const Rect.fromLTWH(0, 0, width, height), gradient);

      // Coral accent bar.
      canvas.drawRect(
        const Rect.fromLTWH(48, height - 168, 72, 8),
        Paint()..color = const Color(0xFFFF3B5C),
      );

      void drawText(String text, double y, double size, FontWeight weight,
          Color color) {
        final painter = TextPainter(
          text: TextSpan(
            text: text,
            style: TextStyle(
              color: color,
              fontSize: size,
              fontWeight: weight,
              height: 1.15,
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: width - 96);
        painter.paint(canvas, Offset(48, y));
      }

      drawText(title, height - 148, 54, FontWeight.w800, const Color(0xFFFFFFFF));
      drawText(subtitle, height - 78, 34, FontWeight.w500,
          const Color(0xFFDDDDDD));
      drawText('Imishong Tunes', 36, 30, FontWeight.w700,
          const Color(0xFFFF3B5C));

      final image =
          await recorder.endRecording().toImage(width.toInt(), height.toInt());
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return null;
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/$fileName');
      await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }
}
