import 'package:file/file.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:vgv_ai_cli/src/document/document.dart';
import 'package:vgv_ai_cli/src/manifest/manifest.dart';
import 'package:vgv_ai_cli/src/model/model.dart';

/// Deletes the directories each removed entry of [entries] left empty, up
/// to the [Scope.cleanupRoot] of its owner in [scope], which is never
/// deleted.
void deleteEmptyDirectories(
  List<ReversedEntry> entries,
  Scope scope,
  Logger logger,
) {
  for (final ReversedEntry(:entry, :outcome) in entries) {
    if (outcome != ReverseOutcome.removed) continue;

    deleteEmptyAbove(
      scope.root.fileSystem.file(entry.path),
      scope.cleanupRoot(entry.owner),
      logger,
    );
  }
}

/// Deletes the directories above [file] that are empty, up to [boundary],
/// which is never deleted.
///
/// The file is already gone by now, so a directory that cannot be deleted
/// is only warned about through [logger].
void deleteEmptyAbove(File file, Directory boundary, Logger logger) {
  try {
    file.parent.deleteEmptyUpTo(boundary);
  } on FileSystemException catch (error) {
    logger.warn(
      'Could not delete the empty directories above ${file.path}: '
      '${error.description}',
    );
  }
}
