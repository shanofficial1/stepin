import 'package:flutter_test/flutter_test.dart';
import 'package:way/engine/localization/simple_two_beacon_tracking.dart';

void main() {
  test(
    'first fix seeds directly, then ramps toward only the newest target',
    () {
      final tracking = SimpleTwoBeaconTracking();
      tracking.advance();
      expect(tracking.metres, isNull);
      tracking.follow(2);
      expect(tracking.metres, 2);
      tracking.follow(8);
      expect(tracking.metres, 2);
      for (var i = 1; i <= 12; i++) {
        tracking.advance();
        expect(tracking.metres, 2 + .5 * i);
      }
      tracking.follow(1);
      tracking.advance();
      expect(tracking.metres, 7.5);
      tracking.follow(7.8);
      tracking.advance();
      expect(tracking.metres, 7.8);
      tracking.follow(null);
      tracking.advance();
      expect(tracking.metres, 7.8);
      tracking.follow(3);
      tracking.advance();
      expect(tracking.metres, 7.3);
      expect(
        SimpleTwoBeaconTracking.interval,
        const Duration(milliseconds: 500),
      );
    },
  );
}
