@TestOn('vm')
library;

import 'dart:io';
import 'dart:isolate';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:searchlight_pdf/src/page_index.dart'
    show PageWriter, BookState, indexPages;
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
  _Source({this.failAt, this.onRead});

  final int? failAt;
  final void Function(int page)? onRead;
  final requested = <int>[];

  @override
  int get pageCount => 100;

  @override
  Future<String> loadPageText(int pageNumber) async {
    if (pageNumber == failAt) throw StateError('read failed');
    onRead?.call(pageNumber);
    requested.add(pageNumber);
    return _rawPage(pageNumber);
  }
}

// Commits every batch but never finishes the book, as when each write
// finds an earlier batch damaged.
final class _ForgetfulWriter implements PageWriter {
  var finishes = 0;
  var closed = false;

  @override
  Future<BookState?> start() async => null;

  @override
  Future<BookState> putBatch(
    int batch,
    int firstPage,
    List<String> raw,
  ) async => (batches: {batch}, pages: 0, complete: false);

  @override
  Future<BookState?> finish() async {
    finishes++;
    return null;
  }

  @override
  void close() => closed = true;
}

String _upper(String word) => word.toUpperCase();

const _queries = ['dragons', '"and fire"', 'elements', 'grid', 'ele'];

// Everything a reader of the index can observe about the book, except
// scores, which each adapter's engine computes its own way.
Object? _dump(PdfPageIndex index) {
  final search = SearchIndex([index.retriever]);
  final progress = index.progress('book', pageCount: 100);
  return {
    'books': index.bookIds,
    'progress': [
      progress.pagesRead,
      progress.searchablePages,
      progress.complete,
    ],
    for (var page = 1; page <= 100; page++)
      'page $page': index.pageText('book', page),
    for (final query in _queries)
      query: {
        for (final hit in search.search(Query.parse(query), limit: 200).hits)
          hit.id: [hit.kind, hit.group, hit.page, hit.matches],
      },
  };
}

typedef _Progress = (int, int, int, bool);

List<_Progress> _events(List<PdfIndexProgress> events) => [
  for (final e in events)
    (e.pagesRead, e.searchablePages, e.pageCount, e.complete),
];

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('pdf_page_index_'));
  tearDown(() => temp.deleteSync(recursive: true));

  // Each adapter, with a way to open the same index again: a new instance
  // on the same folder for disk, the same instance in memory.
  final adapters = <String, PdfPageIndex Function(String name) Function()>{
    'disk': () =>
        (name) => PdfPageIndex.disk('${temp.path}/$name'),
    'memory': () {
      final opened = <String, PdfPageIndex>{};
      return (name) => opened.putIfAbsent(name, PdfPageIndex.memory);
    },
  };

  for (final MapEntry(key: adapter, value: makeOpener) in adapters.entries) {
    group(adapter, () {
      late PdfPageIndex Function(String name) open;
      setUp(() => open = makeOpener());

      test('progress counts only pages with text', () async {
        final index = open('a');
        expect(_events(await index.index(_Source(), bookId: 'book').toList()), [
          (32, 31, 100, false),
          (64, 61, 100, false),
          (96, 93, 100, false),
          (100, 93, 100, false),
          (100, 93, 100, true),
        ]);
        final progress = open('a').progress('book', pageCount: 100);
        expect((progress.pagesRead, progress.searchablePages), (100, 93));
        expect(progress.complete, isTrue);
      });

      test('a cancelled run resumes to the same index as one run', () async {
        await open('whole').index(_Source(), bookId: 'book').drain<void>();

        final first = await open('resumed')
            .index(_Source(), bookId: 'book')
            .first;
        expect((first.pagesRead, first.complete), (32, false));
        final progress = open('resumed').progress('book', pageCount: 100);
        expect(
          (progress.pagesRead, progress.searchablePages, progress.complete),
          (32, 31, false),
        );
        final source = _Source();
        final events = await open('resumed')
            .index(source, bookId: 'book')
            .toList();

        expect(source.requested, [for (var p = 33; p <= 100; p++) p]);
        expect(_events(events).first, (64, 61, 100, false));
        expect(_dump(open('resumed')), _dump(open('whole')));
      });

      test('a run whose source fails resumes to the same index', () async {
        await open('whole').index(_Source(), bookId: 'book').drain<void>();

        await expectLater(
          open('resumed')
              .index(_Source(failAt: 50), bookId: 'book')
              .drain<void>(),
          throwsStateError,
        );
        expect(open('resumed').progress('book', pageCount: 100).pagesRead, 32);
        final source = _Source();
        await open('resumed').index(source, bookId: 'book').drain<void>();

        expect(source.requested.first, 33);
        expect(_dump(open('resumed')), _dump(open('whole')));
      });

      test('a complete book is left as it is', () async {
        await open('a').index(_Source(), bookId: 'book').drain<void>();
        final before = _dump(open('a'));

        final source = _Source();
        final events = await open('a').index(source, bookId: 'book').toList();

        expect(source.requested, isEmpty);
        expect(_events(events), [(100, 93, 100, true)]);
        expect(_dump(open('a')), before);
      });

      test('pages are searchable as each batch commits', () async {
        final index = open('a');
        final search = SearchIndex([index.retriever]);
        final totals = <int>[];
        await for (final _ in index.index(_Source(), bookId: 'book')) {
          totals.add(search.search(Query.parse('dragons'), limit: 0).total);
        }
        expect(totals, [31, 61, 93, 93, 93]);
      });

      test('hits name the book, the page and the matched words, without '
          'stop words', () async {
        final index = open('a');
        await index.index(_Source(), bookId: 'book').drain<void>();
        final hit = SearchIndex([index.retriever])
            .search(Query.parse('"and fire"'), limit: 1)
            .hits
            .single;
        expect(
          (hit.id, hit.kind, hit.group),
          ('page:book:${hit.page}', 'page', 'book'),
        );
        final text = index.pageText('book', hit.page!)!['text']!;
        expect(
          [
            for (final r in hit.matches['text']!)
              text.substring(r.start, r.end),
          ],
          ['fire'],
        );
      });

      test('blank pages are not stored', () async {
        final index = open('a');
        await index.index(_Source(), bookId: 'book').drain<void>();
        for (final page in _blankPages) {
          expect(index.pageText('book', page), isNull, reason: '$page');
        }
        expect(index.pageText('book', 1), isNotNull);
      });

      test(
        'pages and readPages match pageText; blank pages are absent',
        () async {
          final index = open('a');
          await index.index(_Source(), bookId: 'book').drain<void>();
          final pages = index.pages('book');
          expect(pages, [
            for (var p = 1; p <= 100; p++)
              if (!_blankPages.contains(p)) p,
          ]);
          final read = <int, String>{};
          for (var b = 0; b * 32 < 100; b++) {
            read.addAll(
              index.readPages('book', [
                for (var p = b * 32 + 1; p <= b * 32 + 32; p++) p,
              ]),
            );
          }
          expect(read.keys, pages);
          for (var page = 1; page <= 100; page++) {
            expect(read[page], index.pageText('book', page)?['text']);
          }
          expect(index.pages('missing'), isEmpty);
          expect(index.readPages('missing', [1]), isEmpty);
        },
      );

      test('remove drops a book and its pages', () async {
        final index = open('a');
        await index.index(_Source(), bookId: 'book').drain<void>();
        await index.index(_Source(), bookId: 'other').drain<void>();
        index.remove('book');
        expect(index.bookIds, {'other'});
        expect(index.pageText('book', 1), isNull);
        expect(index.progress('book', pageCount: 100).pagesRead, 0);
        final hits = SearchIndex([index.retriever])
            .search(Query.parse('dragons'), limit: 200)
            .hits;
        expect({for (final h in hits) h.group}, {'other'});
        index.remove('missing');
      });
    });
  }

  test('both adapters store the same book', () async {
    final disk = PdfPageIndex.disk('${temp.path}/a');
    final memory = PdfPageIndex.memory();
    await disk.index(_Source(), bookId: 'book').drain<void>();
    await memory.index(_Source(), bookId: 'book').drain<void>();
    expect(_dump(disk), _dump(memory));
  });

  test('both adapters index and search with the given tokenizer', () async {
    for (final index in [
      PdfPageIndex.disk('${temp.path}/a', tokenizer: Tokenizer()),
      PdfPageIndex.memory(tokenizer: Tokenizer()),
    ]) {
      await index.index(_Source(), bookId: 'book').drain<void>();
      final search = SearchIndex([index.retriever]);
      int total(String q) => search.search(Query.parse(q), limit: 0).total;
      // The default tokenizer drops 'and' as a stop word; this one keeps it.
      expect(total('and'), greaterThan(0));
    }
  });

  test('a memory run whose book is removed fails', () async {
    final index = PdfPageIndex.memory();
    await expectLater(
      index
          .index(
            _Source(
              onRead: (page) {
                if (page == 33) index.remove('book');
              },
            ),
            bookId: 'book',
          )
          .drain<void>(),
      throwsStateError,
    );
    expect(index.bookIds, isEmpty);
    expect(index.pageText('book', 1), isNull);
  });

  test('a run that keeps losing batches fails after three passes', () async {
    final writer = _ForgetfulWriter();
    await expectLater(
      indexPages(_Source(), writer).drain<void>(),
      throwsStateError,
    );
    expect(writer.finishes, 3);
    expect(writer.closed, isTrue);
  });

  group('disk', () {
    String dir(String name) => '${temp.path}/$name';

    test('a stop before the book is finished resumes with no reads', () async {
      await PdfPageIndex.disk(dir('whole'))
          .index(_Source(), bookId: 'book')
          .drain<void>();

      final first = await PdfPageIndex.disk(dir('resumed'))
          .index(_Source(), bookId: 'book')
          .take(4)
          .toList();
      expect([for (final e in first) e.complete], [false, false, false, false]);
      expect(
        DiskCollection.open(dir('resumed')).groups['book']!.complete,
        isFalse,
      );

      final source = _Source();
      final events = await PdfPageIndex.disk(dir('resumed'))
          .index(source, bookId: 'book')
          .toList();

      expect(source.requested, isEmpty);
      expect(_events(events), [(100, 93, 100, true)]);
      expect(
        _dump(PdfPageIndex.disk(dir('resumed'))),
        _dump(PdfPageIndex.disk(dir('whole'))),
      );
    });

    test('refuses a custom stemmer, which it cannot record', () {
      expect(
        () =>
            PdfPageIndex.disk(dir('a'), tokenizer: Tokenizer(stemmer: _upper)),
        throwsArgumentError,
      );
    });

    test('a batch lost while resuming is written again', () async {
      await PdfPageIndex.disk(dir('whole'))
          .index(_Source(), bookId: 'book')
          .drain<void>();

      await PdfPageIndex.disk(dir('resumed'))
          .index(_Source(), bookId: 'book')
          .first;
      for (final file in Directory('${dir('resumed')}/segments').listSync()) {
        file.deleteSync();
      }

      final source = _Source();
      final index = PdfPageIndex.disk(dir('resumed'));
      final events = await index.index(source, bookId: 'book').toList();

      expect(source.requested, [
        for (var p = 33; p <= 100; p++) p,
        for (var p = 1; p <= 32; p++) p,
      ]);
      expect(events.last.complete, isTrue);
      expect(events.where((e) => e.complete), hasLength(1));
      expect(index.needsRebuild, isFalse);
      expect(_dump(index), _dump(PdfPageIndex.disk(dir('whole'))));
    });

    test('a worker that fails mid-run fails the stream', () async {
      final directory = dir('a');
      final source = _Source(
        onRead: (page) {
          if (page == 33) Process.runSync('chmod', ['-R', 'a-w', directory]);
        },
      );
      try {
        await expectLater(
          PdfPageIndex.disk(directory)
              .index(source, bookId: 'book')
              .drain<void>(),
          throwsA(isA<RemoteError>()),
        );
      } finally {
        Process.runSync('chmod', ['-R', 'u+w', directory]);
      }
      expect(
        PdfPageIndex.disk(directory).progress('book', pageCount: 100).pagesRead,
        32,
      );
    });

    test('a book another instance finished is visible at once', () async {
      final index = PdfPageIndex.disk(dir('a'));
      await PdfPageIndex.disk(dir('a'))
          .index(_Source(), bookId: 'book')
          .drain<void>();
      final events = await index.index(_Source(), bookId: 'book').toList();
      expect(_events(events), [(100, 93, 100, true)]);
      expect(index.bookIds, {'book'});
      expect(index.pageText('book', 1), isNotNull);
    });

    test('another instance sees new pages after refresh', () async {
      final reader = PdfPageIndex.disk(dir('a'));
      await PdfPageIndex.disk(dir('a'))
          .index(_Source(), bookId: 'book')
          .drain<void>();
      expect(reader.bookIds, isEmpty);
      reader.refresh();
      expect(reader.bookIds, {'book'});
    });

    test('a folder written with another tokenizer needs a rebuild', () async {
      await PdfPageIndex.disk(dir('a'))
          .index(_Source(), bookId: 'book')
          .drain<void>();
      final index = PdfPageIndex.disk(
        dir('a'),
        tokenizer: Tokenizer(language: 'german'),
      );
      expect(index.needsRebuild, isTrue);
      expect(index.bookIds, isEmpty);
    });
  });
}
