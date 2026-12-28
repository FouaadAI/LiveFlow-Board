import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/recipe_scaling.dart';

void main() {
  group('scaleIngredient (Python RecipesEngine.scale_ingredient)', () {
    test('scales a numeric amount and keeps other fields', () {
      final out = scaleIngredient({'name': 'Linsen', 'amount': 250, 'unit': 'g'}, 0.5);
      expect(out['amount'], 125.0);
      expect(out['name'], 'Linsen');
      expect(out['unit'], 'g');
    });

    test('None amount stays None', () {
      final out = scaleIngredient({'name': 'Salz', 'amount': null}, 2.0);
      expect(out.containsKey('amount'), isTrue);
      expect(out['amount'], isNull);
    });

    test('absent amount stays absent', () {
      final out = scaleIngredient({'name': 'Salz'}, 2.0);
      expect(out.containsKey('amount'), isFalse);
    });

    test('non-numeric amount passes through unchanged (Python fallback)', () {
      final out = scaleIngredient({'name': 'x', 'amount': 'abc'}, 2.0);
      expect(out['amount'], 'abc');
    });

    test('numeric string amount is scaled like Python float()', () {
      final out = scaleIngredient({'name': 'x', 'amount': '100'}, 1.5);
      expect(out['amount'], 150.0);
    });

    test('input map is not mutated', () {
      final input = {'name': 'x', 'amount': 100};
      scaleIngredient(input, 2.0);
      expect(input['amount'], 100);
    });
  });

  group('factor bounds (Python SCALE_MIN..SCALE_MAX = 0.5..4.0)', () {
    test('boundary factors are accepted', () {
      expect(scaleIngredient({'amount': 10}, recipeScaleMin)['amount'], 5.0);
      expect(scaleIngredient({'amount': 10}, recipeScaleMax)['amount'], 40.0);
    });

    test('factors outside the range throw', () {
      for (final bad in [0.0, 0.49, 4.01, -1.0, double.nan, double.infinity]) {
        expect(() => scaleIngredient({'amount': 1}, bad), throwsArgumentError);
        expect(() => scaleIngredients([{'amount': 1}], bad), throwsArgumentError);
        expect(() => scaleServings(4, bad), throwsArgumentError);
      }
    });
  });

  group('rounding (Python round(x, 3) / round(x, 2), half-even)', () {
    test('amounts round to 3 decimals', () {
      expect(scaleIngredient({'amount': 1}, 1 / 3 * 3)['amount'], isNotNull);
      expect(scaleIngredient({'amount': 100}, 0.333 + 0.667)['amount'], 100.0);
      expect(scaleIngredient({'amount': 33.3333}, 1.0)['amount'], 33.333);
      expect(scaleIngredient({'amount': 2.0004}, 1.0)['amount'], 2.0);
      expect(scaleIngredient({'amount': 2.0006}, 1.0)['amount'], 2.001);
    });

    test('roundHalfEven ties go to even', () {
      expect(roundHalfEven(0.125, 2), 0.12);
      expect(roundHalfEven(0.375, 2), 0.38);
      expect(roundHalfEven(2.5, 0), 2.0);
      expect(roundHalfEven(3.5, 0), 4.0);
    });

    test('servings scale to 2 decimals; null/0 stay null', () {
      expect(scaleServings(4, 1.5), 6.0);
      expect(scaleServings(4, 0.5), 2.0);
      expect(scaleServings(3, 0.333 + 0.5), closeTo(2.5, 0.001));
      expect(scaleServings(null, 2.0), isNull);
      expect(scaleServings(0, 2.0), isNull);
    });
  });

  group('scaleIngredients', () {
    test('scales maps, passes strings through', () {
      final out = scaleIngredients([
        {'name': 'Mehl', 'amount': 500, 'unit': 'g'},
        'eine Prise Salz',
        {'name': 'Pfeffer', 'amount': null},
      ], 2.0);
      expect((out[0] as Map)['amount'], 1000.0);
      expect(out[1], 'eine Prise Salz');
      expect((out[2] as Map)['amount'], isNull);
    });
  });

  group('parseCookingSteps (Python cooking_steps)', () {
    test('keeps only maps, coerces timer, falls back to position', () {
      final steps = parseCookingSteps([
        {'step': 1, 'text': 'Anbraten', 'timer_sec': 60},
        'kein Schritt',
        {'text': 'Kochen', 'timer_sec': '300'},
        {'step': 5, 'text': 'Ruhen', 'timer_sec': 'abc'},
      ]);
      expect(steps, hasLength(3));
      expect(steps[0].number, 1);
      expect(steps[0].timerSec, 60);
      expect(steps[1].number, 2);
      expect(steps[1].timerSec, 300);
      expect(steps[2].number, 5);
      expect(steps[2].timerSec, isNull);
    });
  });

  group('StepCountdown (pure timer logic)', () {
    test('ticks down only while running and finishes exactly at zero', () {
      final c = StepCountdown(3);
      expect(c.tick(), isFalse); // not started
      c.start();
      expect(c.tick(), isFalse);
      expect(c.remainingSeconds, 2);
      c.pause();
      expect(c.tick(), isFalse);
      expect(c.remainingSeconds, 2);
      c.resume();
      expect(c.tick(), isFalse);
      expect(c.tick(), isTrue);
      expect(c.isFinished, isTrue);
      expect(c.remainingSeconds, 0);
      expect(c.tick(), isFalse);
    });

    test('reset restores the full duration', () {
      final c = StepCountdown(10)..start();
      c.tick();
      c.reset();
      expect(c.remainingSeconds, 10);
      expect(c.isFinished, isFalse);
      expect(c.isRunning, isFalse);
    });

    test('formatCountdown renders m:ss', () {
      expect(formatCountdown(0), '0:00');
      expect(formatCountdown(65), '1:05');
      expect(formatCountdown(600), '10:00');
    });

    test('formatAmount trims trailing zeros', () {
      expect(formatAmount(250.0), '250');
      expect(formatAmount(0.5), '0.5');
      expect(formatAmount(33.333), '33.333');
      expect(formatAmount(null), '');
    });
  });
}
