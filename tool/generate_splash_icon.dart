import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Pure-Dart generator that renders the SheIn Connect splash screen icon
/// into a 1024x1024 RGBA PNG at `assets/icon/app_icon.png`.
///
/// Usage:
///   dart run tool/generate_splash_icon.dart
void main() {
  const int size = 1024;
  final Uint8List rgba = Uint8List(size * size * 4);

  // Palette matching AppTheme & SplashScreen
  const bgR = 18.0, bgG = 18.0, bgB = 18.0; // #121212
  const coralR = 255.0, coralG = 62.0, coralB = 108.0; // #FF3E6C

  // Centered white rounded badge (680x680, corner radius 190)
  const double badgeHalf = 340.0;
  const double badgeRadius = 190.0;
  const double center = size / 2.0;

  // Shopping bag body (centered slightly lower to balance top handle)
  const double bagCx = center;
  const double bagCy = 576.0;
  const double bagHalfW = 158.0;
  const double bagHalfH = 148.0;
  const double bagCornerR = 32.0;
  const double strokeHalf = 19.0; // 38px stroke

  // Top handle arch
  const double handleCx = center;
  const double handleCy = bagCy - bagHalfH; // 428.0
  const double handleMidR = 80.0;

  // Coral accent dot in upper-right interior of the bag
  const double dotCx = 602.0;
  const double dotCy = 508.0;
  const double dotRadius = 38.0;

  for (int y = 0; y < size; y++) {
    for (int x = 0; x < size; x++) {
      final double px = x + 0.5;
      final double py = y + 0.5;

      double r = bgR;
      double g = bgG;
      double b = bgB;

      // 1. Coral outer glow around badge
      final double badgeSdf = _roundedRectSdf(px - center, py - center, badgeHalf, badgeHalf, badgeRadius);
      if (badgeSdf > 0 && badgeSdf < 85.0) {
        final double t = 1.0 - (badgeSdf / 85.0);
        final double glowAlpha = 0.42 * t * t;
        r = _lerp(r, coralR, glowAlpha);
        g = _lerp(g, coralG, glowAlpha);
        b = _lerp(b, coralB, glowAlpha);
      }

      // 2. White rounded square badge
      final double badgeCoverage = _coverage(badgeSdf);
      if (badgeCoverage > 0) {
        r = _lerp(r, 255.0, badgeCoverage);
        g = _lerp(g, 255.0, badgeCoverage);
        b = _lerp(b, 255.0, badgeCoverage);
      }

      // 3. Dark shopping bag outline (body + arch handle)
      final double bodySdf = _roundedRectSdf(px - bagCx, py - bagCy, bagHalfW, bagHalfH, bagCornerR);
      final double bodyStrokeSdf = bodySdf.abs() - strokeHalf;

      double handleStrokeSdf = 999.0;
      if (py <= handleCy + strokeHalf) {
        final double dx = px - handleCx;
        final double dy = py - handleCy;
        final double dist = math.sqrt(dx * dx + dy * dy);
        handleStrokeSdf = (dist - handleMidR).abs() - strokeHalf;
        if (py > handleCy) {
          handleStrokeSdf = math.max(handleStrokeSdf, py - handleCy);
        }
      }

      final double bagCoverage = _coverage(math.min(bodyStrokeSdf, handleStrokeSdf));
      if (bagCoverage > 0) {
        r = _lerp(r, bgR, bagCoverage);
        g = _lerp(g, bgG, bagCoverage);
        b = _lerp(b, bgB, bagCoverage);
      }

      // 4. Coral dot inside upper-right of shopping bag
      final double dotDist = math.sqrt((px - dotCx) * (px - dotCx) + (py - dotCy) * (py - dotCy)) - dotRadius;
      final double dotCoverage = _coverage(dotDist);
      if (dotCoverage > 0) {
        r = _lerp(r, coralR, dotCoverage);
        g = _lerp(g, coralG, dotCoverage);
        b = _lerp(b, coralB, dotCoverage);
      }

      final int idx = (y * size + x) * 4;
      rgba[idx] = r.round().clamp(0, 255);
      rgba[idx + 1] = g.round().clamp(0, 255);
      rgba[idx + 2] = b.round().clamp(0, 255);
      rgba[idx + 3] = 255;
    }
  }

  final outFile = File('assets/icon/app_icon.png');
  outFile.parent.createSync(recursive: true);
  outFile.writeAsBytesSync(_encodePng(size, size, rgba));
  stdout.writeln('Generated splash icon PNG at ${outFile.path} (${size}x$size)');
}

double _roundedRectSdf(double px, double py, double halfW, double halfH, double radius) {
  final double qx = px.abs() - (halfW - radius);
  final double qy = py.abs() - (halfH - radius);
  final double outX = math.max(qx, 0.0);
  final double outY = math.max(qy, 0.0);
  return math.sqrt(outX * outX + outY * outY) + math.min(math.max(qx, qy), 0.0) - radius;
}

double _coverage(double sdf) {
  if (sdf <= -0.75) return 1.0;
  if (sdf >= 0.75) return 0.0;
  return 0.5 - (sdf / 1.5);
}

double _lerp(double a, double b, double t) => a + (b - a) * t;

Uint8List _encodePng(int width, int height, Uint8List rgba) {
  final rawScanlines = BytesBuilder(copy: false);
  final int stride = width * 4;
  for (int y = 0; y < height; y++) {
    rawScanlines.addByte(0); // filter type 0 (None)
    rawScanlines.add(Uint8List.sublistView(rgba, y * stride, (y + 1) * stride));
  }
  final compressed = zlib.encode(rawScanlines.toBytes());

  final out = BytesBuilder(copy: false);
  out.add(const [137, 80, 78, 71, 13, 10, 26, 10]); // PNG signature

  // IHDR
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());

  // IDAT
  _writeChunk(out, 'IDAT', Uint8List.fromList(compressed));

  // IEND
  _writeChunk(out, 'IEND', Uint8List(0));

  return out.toBytes();
}

void _writeChunk(BytesBuilder out, String type, Uint8List data) {
  final typeBytes = type.codeUnits;
  final len = ByteData(4)..setUint32(0, data.length);
  out.add(len.buffer.asUint8List());
  out.add(typeBytes);
  out.add(data);

  final crcInput = Uint8List(4 + data.length);
  crcInput.setRange(0, 4, typeBytes);
  crcInput.setRange(4, crcInput.length, data);
  final crc = ByteData(4)..setUint32(0, _crc32(crcInput));
  out.add(crc.buffer.asUint8List());
}

int _crc32(Uint8List bytes) {
  int crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (int i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return crc ^ 0xFFFFFFFF;
}
