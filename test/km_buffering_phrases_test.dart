import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/km_buffering_phrases.dart';

void main() {
  test('generates 20,000 distinct buffering phrases', () {
    expect(KmBufferingPhraseGenerator.total, 20000);
    final phrases = <String>{
      for (var i = 0; i < KmBufferingPhraseGenerator.total; i++)
        KmBufferingPhraseGenerator.phraseAt(i),
    };
    expect(phrases, hasLength(20000));
  });

  test('wraps phrase indexes safely', () {
    expect(
      KmBufferingPhraseGenerator.phraseAt(20000),
      KmBufferingPhraseGenerator.phraseAt(0),
    );
  });
}
