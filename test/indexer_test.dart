import 'dart:io';
import 'dart:isolate';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:test/test.dart';

const _blankPages = {5, 40, 41, 97, 98, 99, 100};

// 100 pages: four batches of 32, 32, 32, and 4. Batch 3 has no text at all.
String _rawPage(int page) {
  if (page == 40) return '  \n\t ';
  if (_blankPages.contains(page)) return '';
  final fire = page % 3 == 0 ? ' and fire' : '';
  return 'Page $page tells of dragons$fire.\nGrid\u0002based ele\u0002ments.';
}

final class _Source implements PdfTextSource {
  _Source({this.failAt, this.poisonAt});

  final int? failAt;
  final int? poisonAt;
  final requested = <int>[];

  @override
  int get pageCount => 100;

  @override
  Future<String> loadPageText(int pageNumber) async {
    if (pageNumber == failAt) throw StateError('read failed');
    requested.add(pageNumber);
    return pageNumber == poisonAt ? 'poison' : _rawPage(pageNumber);
  }
}

// Stemmers run inside the indexing isolate while it writes a batch.
String _exitOnPoison(String word) {
  if (word == 'poison') Isolate.exit();
  return word;
}

String _throwOnPoison(String word) {
  if (word == 'poison') throw StateError('poisoned');
  return word;
}

// Everything a reader of the collection can observe about the book.
Object? _dump(String directory) {
  final collection = DiskCollection.open(directory);
  final group = collection.groups['book']!;
  return {
    'complete': group.complete,
    'batches': group.batches,
    'pages': group.pages,
    for (var page = 1; page <= 100; page++)
      'page $page': collection.pageText('book', page),
    for (final query in ['dragons', '"and fire"', 'elements', 'grid', 'ele'])
      query: [
        for (final hit
            in collection.search(Query.parse(query), limit: 200).hits)
          [hit.group, hit.page, hit.score, hit.matches],
      ],
  };
}

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('pdf_indexer_'));
  tearDown(() => temp.deleteSync(recursive: true));

  String dir(String name) => '${temp.path}/$name';

  test('progress counts only pages with text', () async {
    final events = await PdfBookIndexer(
      dir('a'),
    ).index(_Source(), bookId: 'book').toList();

    expect(
      [
        for (final e in events)
          (e.pagesRead, e.searchablePages, e.pageCount, e.complete),
      ],
      [
        (32, 31, 100, false),
        (64, 61, 100, false),
        (96, 93, 100, false),
        (100, 93, 100, false),
        (100, 93, 100, true),
      ],
    );
    final group = DiskCollection.open(dir('a')).groups['book']!;
    expect((group.complete, group.pages), (true, 93));
  });

  test('a cancelled run resumes to the same index as one run', () async {
    await PdfBookIndexer(
      dir('whole'),
    ).index(_Source(), bookId: 'book').drain<void>();

    final indexer = PdfBookIndexer(dir('resumed'));
    final first = await indexer.index(_Source(), bookId: 'book').first;
    expect((first.pagesRead, first.complete), (32, false));
    final source = _Source();
    final events = await indexer.index(source, bookId: 'book').toList();

    expect(source.requested, [for (var p = 33; p <= 100; p++) p]);
    expect([for (final e in events) (e.pagesRead, e.searchablePages)].first, (
      64,
      61,
    ));
    expect(_dump(dir('resumed')), _dump(dir('whole')));
  });

  test('a run whose source fails resumes to the same index', () async {
    await PdfBookIndexer(
      dir('whole'),
    ).index(_Source(), bookId: 'book').drain<void>();

    final indexer = PdfBookIndexer(dir('resumed'));
    await expectLater(
      indexer.index(_Source(failAt: 50), bookId: 'book').drain<void>(),
      throwsStateError,
    );
    expect(DiskCollection.open(dir('resumed')).groups['book']!.batches, [0]);
    final source = _Source();
    await indexer.index(source, bookId: 'book').drain<void>();

    expect(source.requested.first, 33);
    expect(_dump(dir('resumed')), _dump(dir('whole')));
  });

  test('a stop before the group is finished resumes with no reads', () async {
    await PdfBookIndexer(
      dir('whole'),
    ).index(_Source(), bookId: 'book').drain<void>();

    final indexer = PdfBookIndexer(dir('resumed'));
    final first = await indexer
        .index(_Source(), bookId: 'book')
        .take(4)
        .toList();
    expect([for (final e in first) e.complete], [false, false, false, false]);
    final group = DiskCollection.open(dir('resumed')).groups['book']!;
    expect(group.complete, isFalse);
    expect(group.batches, [0, 1, 2, 3]);

    final source = _Source();
    final events = await indexer.index(source, bookId: 'book').toList();

    expect(source.requested, isEmpty);
    expect(
      [
        for (final e in events)
          (e.pagesRead, e.searchablePages, e.pageCount, e.complete),
      ],
      [(100, 93, 100, true)],
    );
    expect(_dump(dir('resumed')), _dump(dir('whole')));
  });

  test('a worker that exits mid-batch fails the stream', () async {
    final indexer = PdfBookIndexer(
      dir('a'),
      tokenizer: Tokenizer(stemmer: _exitOnPoison),
    );
    await expectLater(
      indexer.index(_Source(poisonAt: 50), bookId: 'book').drain<void>(),
      throwsStateError,
    );
    expect(DiskCollection.open(dir('a')).groups['book']!.batches, [0]);
  });

  test('a worker that throws mid-batch fails the stream', () async {
    final indexer = PdfBookIndexer(
      dir('a'),
      tokenizer: Tokenizer(stemmer: _throwOnPoison),
    );
    await expectLater(
      indexer.index(_Source(poisonAt: 50), bookId: 'book').drain<void>(),
      throwsA(
        isA<RemoteError>().having(
          (e) => e.toString(),
          'error',
          contains('poisoned'),
        ),
      ),
    );
    expect(DiskCollection.open(dir('a')).groups['book']!.batches, [0]);
  });

  test('a batch lost while resuming is written again', () async {
    await PdfBookIndexer(
      dir('whole'),
    ).index(_Source(), bookId: 'book').drain<void>();

    final indexer = PdfBookIndexer(dir('resumed'));
    await indexer.index(_Source(), bookId: 'book').first;
    for (final file in Directory('${dir('resumed')}/segments').listSync()) {
      file.deleteSync();
    }

    final source = _Source();
    final events = await indexer.index(source, bookId: 'book').toList();

    expect(source.requested, [
      for (var p = 33; p <= 100; p++) p,
      for (var p = 1; p <= 32; p++) p,
    ]);
    expect(events.last.complete, isTrue);
    expect(events.where((e) => e.complete), hasLength(1));
    expect(DiskCollection.open(dir('resumed')).needsRebuild, isFalse);
    expect(_dump(dir('resumed')), _dump(dir('whole')));
  });

  test('a complete book is left as it is', () async {
    final indexer = PdfBookIndexer(dir('a'));
    await indexer.index(_Source(), bookId: 'book').drain<void>();
    final before = _dump(dir('a'));

    final source = _Source();
    final events = await indexer.index(source, bookId: 'book').toList();

    expect(source.requested, isEmpty);
    expect(
      [for (final e in events) (e.pagesRead, e.searchablePages, e.complete)],
      [(100, 93, true)],
    );
    expect(_dump(dir('a')), before);
  });

  test('pages are searchable as each batch commits', () async {
    final reader = DiskCollection.open(dir('a'));
    final totals = <int>[];
    await for (final _ in PdfBookIndexer(
      dir('a'),
    ).index(_Source(), bookId: 'book')) {
      reader.refresh();
      totals.add(reader.search(Query.parse('dragons')).total);
    }
    expect(totals, [31, 61, 93, 93, 93]);
  });
}
