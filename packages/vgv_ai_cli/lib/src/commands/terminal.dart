import 'dart:io' show Stdin, StdinException, stdin;

/// Whether [input], or stdin when none is given, is a terminal a picker can
/// read keys from.
///
/// [Stdin.hasTerminal] is true for any character device, `/dev/null`
/// included, where setting the echo mode a picker needs fails. Reading the
/// echo mode fails the same way, so only a stream it can be read from counts.
bool stdinIsTerminal([Stdin? input]) {
  final stream = input ?? stdin;
  if (!stream.hasTerminal) return false;
  try {
    stream.echoMode;
    return true;
  } on StdinException {
    return false;
  }
}
