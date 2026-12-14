import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/translate/translate.dart';

void main() {
  test('installCommandPreamble exports the vgv_ai install command', () {
    expect(
      installCommandPreamble,
      "export VGV_AI_INSTALL_COMMAND='vgv_ai install --plugin'\n",
    );
  });

  test('every preamble exports the install command', () {
    for (final preamble in [
      codexPreamble,
      copilotPreamble,
      antigravityPreamble,
    ]) {
      expect(preamble, contains(installCommandPreamble));
    }
  });
}
