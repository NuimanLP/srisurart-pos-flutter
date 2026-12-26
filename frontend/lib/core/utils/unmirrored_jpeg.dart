import 'dart:typed_data';

/// [jpeg], a photo stored left-right mirrored, tagged so that decoding it
/// ([shrinkProductPhoto]) shows it the right way round: EXIF orientation 2,
/// no re-encode. Anything that is not a JPEG comes back as it is.
///
/// `camera_web` mirrors every photo of a camera that does not say it is a back
/// camera — a PC webcam, an iPad's front camera — which makes the text on a
/// product unreadable.
Uint8List unmirroredJpeg(Uint8List jpeg) {
  if (jpeg.length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return jpeg;
  // After the JFIF header, which has to come first.
  var at = 2;
  if (jpeg.length > 6 && jpeg[2] == 0xFF && jpeg[3] == 0xE0) {
    at = 4 + (jpeg[4] << 8 | jpeg[5]);
    if (at > jpeg.length) return jpeg;
  }
  const exif = [
    0xFF, 0xE1, 0x00, 0x22, // APP1, 34 bytes
    0x45, 0x78, 0x69, 0x66, 0x00, 0x00, // "Exif"
    0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // big-endian, IFD0 at 8
    0x00, 0x01, // one entry
    0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, // orientation, SHORT × 1
    0x00, 0x02, 0x00, 0x00, // 2 = mirrored
    0x00, 0x00, 0x00, 0x00, // no next IFD
  ];
  return Uint8List.fromList([
    ...jpeg.sublist(0, at),
    ...exif,
    ...jpeg.sublist(at),
  ]);
}
