import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/commands/doctor/model/model.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

void main() {
  group(PluginCopy, () {
    const plugin = PluginRef(
      name: 'vgv-wingspan',
      repo: 'VeryGoodOpenSource/vgv-wingspan',
      version: '1.0.0',
      gitRef: 'v1.0.0',
    );

    PluginCopy copy({required PluginSnapshot? recorded, String? resolved}) =>
        PluginCopy.of(plugin, recorded: recorded, resolved: resolved);

    test('is current from the pinned tag and the hash it resolves to', () {
      final current = copy(
        recorded: const PluginSnapshot(tag: 'v1.0.0', sha256: 'abc'),
        resolved: 'abc',
      );

      expect(current.status, CopyStatus.current);
      expect(current.finding, isNull);
    });

    test('is current from the pinned tag when nothing was resolved', () {
      final current = copy(
        recorded: const PluginSnapshot(tag: 'v1.0.0', sha256: 'abc'),
      );

      expect(current.status, CopyStatus.current);
      expect(current.finding, isNull);
    });

    test('is only noted when the manifest records no snapshot', () {
      final unrecorded = copy(recorded: null, resolved: 'abc');

      expect(unrecorded.status, CopyStatus.unrecorded);
      expect(unrecorded.finding?.kind, FindingKind.warning);
      expect(
        unrecorded.finding?.message,
        'vgv-wingspan has no tag or content hash recorded, so its copy was '
        'not checked',
      );
    });

    test('is stale from another tag, whatever its hash', () {
      final retagged = copy(
        recorded: const PluginSnapshot(tag: 'v0.9.0', sha256: 'abc'),
        resolved: 'abc',
      );

      expect(retagged.status, CopyStatus.retagged);
      expect(retagged.finding?.kind, FindingKind.stale);
      expect(
        retagged.finding?.message,
        'vgv-wingspan installed from tag v0.9.0, v1.0.0 pinned',
      );
    });

    test('is stale when the pinned tag resolves to other files', () {
      final changed = copy(
        recorded: const PluginSnapshot(tag: 'v1.0.0', sha256: 'abc'),
        resolved: 'def',
      );

      expect(changed.status, CopyStatus.changed);
      expect(changed.finding?.kind, FindingKind.stale);
      expect(
        changed.finding?.message,
        'vgv-wingspan changed since install: its files no longer hash to '
        'what v1.0.0 resolves to',
      );
    });
  });
}
