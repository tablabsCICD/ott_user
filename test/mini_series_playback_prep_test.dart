import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/pages/shorts%20page/component/ShortsPlayerPage.dart';

void main() {
  test('posters are warmed only around the current episode (bounded)', () {
    expect(neighbourPosterIndexes(0, 11), [1, 2]);
    expect(neighbourPosterIndexes(5, 11), [4, 6, 7]);
    expect(neighbourPosterIndexes(10, 11), [9]);
    expect(neighbourPosterIndexes(0, 1), isEmpty);
    expect(neighbourPosterIndexes(0, 0), isEmpty);
  });

  test('the series refresh after a view waits for the episode to start', () {
    expect(viewRefreshDelay, greaterThan(Duration.zero));
    expect(viewRefreshDelay, lessThanOrEqualTo(const Duration(seconds: 10)));
  });
}
