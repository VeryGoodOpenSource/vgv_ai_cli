import 'dart:io' show Stdin, StdinException;

import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/commands/terminal.dart';

class _MockStdin extends Mock implements Stdin;

void main() {
  group('stdinIsTerminal', () {
    late Stdin input;

    setUp(() {
      input = _MockStdin();
    });

    test('is false when stdin has no terminal', () {
      when(() => input.hasTerminal).thenReturn(false);

      expect(stdinIsTerminal(input), isFalse);
      verifyNever(() => input.echoMode);
    });

    test('is true when the echo mode can be read', () {
      when(() => input.hasTerminal).thenReturn(true);
      when(() => input.echoMode).thenReturn(true);

      expect(stdinIsTerminal(input), isTrue);
    });

    test('is false when the echo mode cannot be read, as on /dev/null', () {
      when(() => input.hasTerminal).thenReturn(true);
      when(() => input.echoMode)
          .thenThrow(const StdinException('Error getting terminal echo mode'));

      expect(stdinIsTerminal(input), isFalse);
    });
  });
}
