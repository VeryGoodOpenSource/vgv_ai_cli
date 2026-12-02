import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart';

/// Hashes what a resolved plugin holds, so a manifest can tell two copies of
/// it apart even when they share a tag.
extension ContentHash on Directory {
  /// The SHA-256 of every file under this directory but its `.git`, as hex.
  ///
  /// Each file is listed by its `/`-separated path with the SHA-256 of its
  /// bytes, in path order, and the list is hashed, so the result is the same
  /// on every machine and changes when a file is added, removed, renamed or
  /// edited. A symlink is hashed by where it points rather than followed, so
  /// a link out of the directory, or a cycle, cannot change or hang it.
  String contentHash() {
    final path = fileSystem.path;
    final entities = [
      for (final entity in listSync(followLinks: false))
        if (path.basename(entity.path) != '.git')
          if (entity is Directory)
            ...entity.listSync(recursive: true, followLinks: false)
          else
            entity,
    ];

    final hashes = <String, Digest>{
      for (final entity in entities)
        if (_bytes(entity) case final bytes?)
          path.split(path.relative(entity.path, from: this.path)).join('/'):
              sha256.convert(bytes),
    };
    final listing = [
      for (final name in hashes.keys.toList()..sort()) '${hashes[name]}  $name',
    ];
    return sha256.convert(utf8.encode(listing.join('\n'))).toString();
  }

  /// What [entity] is hashed by: a file's bytes, or where a link points, or
  /// null for a directory, which only its files stand for.
  static List<int>? _bytes(FileSystemEntity entity) => switch (entity) {
    final File file => file.readAsBytesSync(),
    final Link link => utf8.encode(link.targetSync()),
    _ => null,
  };
}
