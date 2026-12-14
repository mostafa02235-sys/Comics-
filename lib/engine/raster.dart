import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// A plain RGBA8888 pixel buffer. All heavy image work runs on these inside
/// background isolates so the UI stays smooth even with large pages.
class Raster {
  final int width;
  final int height;
  final Uint8List px; // RGBA, row major

  Raster(this.width, this.height, this.px);

  factory Raster.blank(int w, int h) => Raster(w, h, Uint8List(w * h * 4));

  Raster clone() => Raster(width, height, Uint8List.fromList(px));

  static Raster fromImage(img.Image im) {
    final rgba = im.convert(format: img.Format.uint8, numChannels: 4);
    final bytes = rgba.getBytes(order: img.ChannelOrder.rgba);
    return Raster(im.width, im.height, Uint8List.fromList(bytes));
  }

  static Raster decode(Uint8List bytes) {
    final im = img.decodeImage(bytes);
    if (im == null) {
      throw const FormatException('Unsupported or corrupted image');
    }
    return fromImage(im);
  }

  static Raster decodeFile(String path) =>
      decode(File(path).readAsBytesSync());

  img.Image toImage() => img.Image.fromBytes(
        width: width,
        height: height,
        bytes: px.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );

  Uint8List encodePng() => img.encodePng(toImage(), level: 4);

  Uint8List encodeJpg(int quality) {
    // JPG has no alpha: flatten on white first.
    final o = Uint8List(width * height * 3);
    for (int i = 0, j = 0; i < px.length; i += 4, j += 3) {
      final a = px[i + 3];
      if (a == 255) {
        o[j] = px[i];
        o[j + 1] = px[i + 1];
        o[j + 2] = px[i + 2];
      } else {
        o[j] = (px[i] * a + 255 * (255 - a)) ~/ 255;
        o[j + 1] = (px[i + 1] * a + 255 * (255 - a)) ~/ 255;
        o[j + 2] = (px[i + 2] * a + 255 * (255 - a)) ~/ 255;
      }
    }
    final rgb = img.Image.fromBytes(
        width: width,
        height: height,
        bytes: o.buffer,
        numChannels: 3,
        order: img.ChannelOrder.rgb);
    return img.encodeJpg(rgb, quality: quality);
  }

  int lumAt(int x, int y) {
    final i = (y * width + x) * 4;
    return (px[i] * 299 + px[i + 1] * 587 + px[i + 2] * 114) ~/ 1000;
  }

  /// Grayscale copy downscaled to at most [maxPixels] pixels.
  /// Returns the luminance plane, its size and the scale (small / original).
  (Uint8List, int, int, double) luminance({int maxPixels = 4000000}) {
    final total = width * height;
    final scale = total > maxPixels ? math.sqrt(maxPixels / total) : 1.0;
    final w = (width * scale).round().clamp(1, width);
    final h = (height * scale).round().clamp(1, height);
    final out = Uint8List(w * h);
    for (int y = 0; y < h; y++) {
      final sy = ((y + 0.5) / scale).floor().clamp(0, height - 1);
      for (int x = 0; x < w; x++) {
        final sx = ((x + 0.5) / scale).floor().clamp(0, width - 1);
        out[y * w + x] = lumAt(sx, sy);
      }
    }
    return (out, w, h, scale);
  }

  Raster crop(int x, int y, int w, int h) {
    x = x.clamp(0, width - 1);
    y = y.clamp(0, height - 1);
    w = w.clamp(1, width - x);
    h = h.clamp(1, height - y);
    final out = Uint8List(w * h * 4);
    for (int r = 0; r < h; r++) {
      final src = ((y + r) * width + x) * 4;
      out.setRange(r * w * 4, (r + 1) * w * 4, px, src);
    }
    return Raster(w, h, out);
  }

  /// Scales by an integer-free factor with bilinear filtering (image package).
  Raster resized(int w, int h) {
    final r = img.copyResize(toImage(),
        width: w, height: h, interpolation: img.Interpolation.linear);
    return fromImage(r);
  }

  /// Straight-alpha "source over" compositing of [src] at ([dx], [dy]).
  void blendOver(Raster src, int dx, int dy) {
    for (int y = 0; y < src.height; y++) {
      final ty = y + dy;
      if (ty < 0 || ty >= height) continue;
      for (int x = 0; x < src.width; x++) {
        final tx = x + dx;
        if (tx < 0 || tx >= width) continue;
        final si = (y * src.width + x) * 4;
        final a = src.px[si + 3];
        if (a == 0) continue;
        final di = (ty * width + tx) * 4;
        if (a == 255) {
          px[di] = src.px[si];
          px[di + 1] = src.px[si + 1];
          px[di + 2] = src.px[si + 2];
          px[di + 3] = 255;
        } else {
          final ia = 255 - a;
          px[di] = (src.px[si] * a + px[di] * ia) ~/ 255;
          px[di + 1] = (src.px[si + 1] * a + px[di + 1] * ia) ~/ 255;
          px[di + 2] = (src.px[si + 2] * a + px[di + 2] * ia) ~/ 255;
          final da = px[di + 3];
          px[di + 3] = (a + da * ia ~/ 255).clamp(0, 255);
        }
      }
    }
  }
}
