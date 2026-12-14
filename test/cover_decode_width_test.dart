import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/widgets/cover_image.dart';

void main() {
  group('coverDecodeWidth', () {
    test('細卡維持下限 440', () {
      expect(coverDecodeWidth(110, 3), 440);
      expect(coverDecodeWidth(152, 1), 440);
      expect(coverDecodeWidth(0, 2), 440);
      expect(coverDecodeWidth(double.infinity, 2), 440);
    });
    test('跟顯示闊度 × DPR 分桶', () {
      expect(coverDecodeWidth(200, 3), 640);
      expect(coverDecodeWidth(390, 3), 1216);
      expect(coverDecodeWidth(800, 1), 832);
    });
    test('上限 1600', () {
      expect(coverDecodeWidth(1200, 2), 1600);
      expect(coverDecodeWidth(4000, 3), 1600);
    });
    test('DPR 異常當 1', () {
      expect(coverDecodeWidth(800, 0), 832);
      expect(coverDecodeWidth(800, double.nan), 832);
    });
  });
}
