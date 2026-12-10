import 'dart:convert';
import 'dart:io';

/// Fails while publishing this package would ship a dependency users
/// cannot resolve.
///
///     dart run tool/release_check.dart
///
/// Passes when `pubspec.yaml` sets `publish_to: none`, which makes
/// `dart pub publish` refuse. Otherwise it fails while `pubspec.yaml` has
/// `dependency_overrides`, or while the lowest searchlight version that
/// `dependencies` allows is not on pub.dev. CI runs it on every change, so
/// removing `publish_to: none` before the override is gone fails CI.
Future<void> main() async {
  final lines = File('pubspec.yaml').readAsLinesSync();
  if (lines.contains('publish_to: none')) {
    stdout.writeln('OK: publish_to: none blocks publishing.');
    return;
  }
  final problems = <String>[
    if (lines.any((l) => l.startsWith('dependency_overrides:')))
      'pubspec.yaml has dependency_overrides.',
  ];
  final constraint = lines
      .map(RegExp(r'^  searchlight: \^(\S+)$').firstMatch)
      .nonNulls
      .firstOrNull;
  if (constraint == null) {
    problems.add('pubspec.yaml has no "searchlight: ^x.y.z" dependency.');
  } else {
    final wanted = constraint[1]!;
    final published = await _publishedVersions('searchlight');
    if (!published.contains(wanted)) {
      problems.add('searchlight $wanted is not on pub.dev.');
    }
  }
  if (problems.isEmpty) {
    stdout.writeln('OK: no overrides, and searchlight resolves from pub.dev.');
    return;
  }
  stderr
    ..writeln('Not releasable:')
    ..writeln(problems.map((p) => '- $p').join('\n'))
    ..writeln(
      'Publish searchlight first, then remove dependency_overrides, or '
      'set publish_to: none until then.',
    );
  exitCode = 1;
}

Future<Set<String>> _publishedVersions(String package) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.https('pub.dev', '/api/packages/$package'),
    );
    final response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('pub.dev answered ${response.statusCode}');
    }
    final body = await response.transform(utf8.decoder).join();
    final versions =
        (jsonDecode(body) as Map<String, Object?>)['versions']! as List;
    return {
      for (final v in versions)
        (v as Map<String, Object?>)['version']! as String,
    };
  } finally {
    client.close();
  }
}
