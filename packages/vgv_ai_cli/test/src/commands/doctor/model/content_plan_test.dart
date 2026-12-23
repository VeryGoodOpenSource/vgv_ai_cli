import 'package:file/memory.dart';
import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/commands/doctor/model/model.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_cli/src/reconcile/reconcile.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

void main() {
  group(ContentPlan, () {
    final fs = MemoryFileSystem.test();

    AppliedChange applied(
      String path,
      ChangeOutcome outcome, {
      Harness? harness,
    }) => AppliedChange(
      change: PlannedChange.text(
        file: fs.file(path),
        contents: 'vgv',
        harness: harness,
      ),
      outcome: outcome,
    );

    OwnedFile entry(String path) =>
        OwnedFile(path: path, owner: null, sha256: 'x');

    test('writes a path only when install would create or change it', () {
      final plan = ContentPlan([
        applied('/created', ChangeOutcome.created),
        applied('/updated', ChangeOutcome.updated),
        applied('/partial', ChangeOutcome.partial),
        applied('/unchanged', ChangeOutcome.unchanged),
        applied('/skipped', ChangeOutcome.skipped),
        applied('/unparseable', ChangeOutcome.unparseable),
        applied('/failed', ChangeOutcome.failed),
      ]);

      expect(
        [
          for (final path in [
            '/created',
            '/updated',
            '/partial',
            '/unchanged',
            '/skipped',
            '/unparseable',
            '/failed',
            '/unplanned',
          ])
            if (plan.writes(path)) path,
        ],
        ['/created', '/updated', '/partial'],
      );
    });

    test('orphans an entry it no longer plans', () {
      final plan = ContentPlan([applied('/kept', ChangeOutcome.unchanged)]);

      expect(plan.orphans(entry('/kept')), isFalse);
      expect(plan.orphans(entry('/gone')), isTrue);
    });

    test('lists the writes for an owner that are not recorded yet', () {
      final plan = ContentPlan([
        applied('/recorded', ChangeOutcome.updated, harness: Harness.codex),
        applied('/new', ChangeOutcome.created, harness: Harness.codex),
        applied('/same', ChangeOutcome.unchanged, harness: Harness.codex),
        applied('/other', ChangeOutcome.created, harness: Harness.pi),
        applied('/shared', ChangeOutcome.created),
      ]);
      final manifest = InstallManifest([entry('/recorded')]);

      expect(plan.additions(Harness.codex, manifest), ['/new']);
      expect(plan.additions(null, manifest), ['/shared']);
    });

    test('without a plan, writes, orphans and adds nothing', () {
      final plan = ContentPlan.none();

      expect(plan.writes('/a'), isFalse);
      expect(plan.orphans(entry('/a')), isFalse);
      expect(plan.additions(null, InstallManifest()), isEmpty);
      expect(plan.skipped, isNull);
    });

    test('unchecked, writes, orphans and adds nothing, and says why', () {
      const why = Finding.manual('content not checked', step: 'fix it');
      final plan = ContentPlan.unchecked(why);

      expect(plan.writes('/a'), isFalse);
      expect(plan.orphans(entry('/a')), isFalse);
      expect(plan.additions(null, InstallManifest()), isEmpty);
      expect(plan.skipped, why);
    });

    test('from a dry run, has nothing skipped', () {
      expect(ContentPlan(const []).skipped, isNull);
    });

    test('knows the hash of each plugin the dry run resolved', () {
      final plan = ContentPlan(
        const [],
        plugins: [
          PluginDirectory(
            plugin: vgvPlugins.first,
            directory: fs.directory('/plugin'),
            sha256: 'abc',
          ),
        ],
      );

      expect(plan.sha256Of(vgvPlugins.first.name), 'abc');
      expect(plan.sha256Of('unknown'), isNull);
      expect(ContentPlan.none().sha256Of(vgvPlugins.first.name), isNull);
      expect(
        ContentPlan.unchecked(const Finding.manual('a', step: 'b'))
            .sha256Of(vgvPlugins.first.name),
        isNull,
      );
    });
  });
}
