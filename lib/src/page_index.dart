import 'dart:async';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/src/disk_page_index_stub.dart'
    if (dart.library.io) 'package:searchlight_pdf/src/disk_page_index_io.dart';
import 'package:searchlight_pdf/src/page_text.dart';
import 'package:searchlight_pdf/src/text_source.dart';

/// How far indexing a book has got.
final class PdfIndexProgress {
  /// Creates a progress report.
  const PdfIndexProgress({
    required this.pagesRead,
    required this.searchablePages,
    required this.pageCount,
    required this.complete,
  });

  /// Pages read so far, with or without text.
  final int pagesRead;

  /// Pages read so far that have text and can be found by search. Pages
  /// without text, such as scans and blank pages, are not indexed and not
  /// counted.
  final int searchablePages;

  /// Pages in the book.
  final int pageCount;

  /// Whether every page is read and the book is complete.
  final bool complete;
}

/// The searchable text of PDF books, one group of pages per book.
///
/// Pages are read from a [PdfTextSource] in batches of [batchSize],
/// normalized with [normalizePdfPageText], and stored with `text` and `alt`
/// fields; pages without text are skipped. A committed batch is searchable
/// at once. A run that stops early resumes from the committed batches.
/// Indexing and search use the same tokenizer.
///
/// Search the pages through [retriever] in a [SearchIndex]. Each hit has
/// the id `page:<bookId>:<page>`, kind `page`, the book as its group, and
/// match ranges into [pageText].
abstract interface class PdfPageIndex {
  /// Pages in a [DiskCollection] in [directory]. [index] analyzes and
  /// writes batches on a short-lived isolate. Opening the index, [remove],
  /// [refresh], [pageText], and searches through [retriever] read and write
  /// files synchronously on the calling isolate.
  ///
  /// Throws [UnsupportedError] on the web, where there is no file system.
  factory PdfPageIndex.disk(String directory, {Tokenizer? tokenizer}) =>
      openDiskPageIndex(directory, tokenizer);

  /// Pages in an in-memory [Searchlight] database, on every platform. They
  /// last as long as the index. Without a [tokenizer], text is read as
  /// [DiskCollection] reads it by default: English, with stemming and stop
  /// words.
  factory PdfPageIndex.memory({Tokenizer? tokenizer}) = _MemoryPageIndex;

  /// Pages per batch. Fixed, so a resumed run maps each committed batch to
  /// the same pages.
  static const batchSize = 32;

  /// Indexes [source] as book [bookId], skipping committed batches, and
  /// emits progress after each batch and once more when the book is
  /// complete. A complete book is left as it is.
  ///
  /// Cancelling the subscription stops after the current batch commits.
  Stream<PdfIndexProgress> index(
    PdfTextSource source, {
    required String bookId,
  });

  /// How far book [bookId], which has [pageCount] pages, is indexed.
  PdfIndexProgress progress(String bookId, {required int pageCount});

  /// The books with at least one committed batch.
  Set<String> get bookIds;

  /// Whether the stored pages were dropped because they were written in
  /// another format or with another tokenizer, or a damaged file was
  /// found, so books need indexing again. Always false in memory.
  bool get needsRebuild;

  /// Removes book [bookId]. Does nothing when it is absent.
  void remove(String bookId);

  /// Reads changes another instance wrote to the same directory. Does
  /// nothing in memory.
  void refresh();

  /// The pages, for a [SearchIndex].
  Retriever get retriever;

  /// The `text` and `alt` fields of [page] of book [bookId], or null when
  /// the page is not indexed.
  Map<String, String>? pageText(String bookId, int page);

  /// The indexed page numbers of book [bookId], ascending. Pages without
  /// text are not indexed, so they are absent.
  List<int> pages(String bookId);

  /// The `text` field of each of [pages] of book [bookId], keyed
  /// by page number in ascending order; pages that are not indexed are left
  /// out. For reading many pages at once: the disk index opens each of the
  /// book's files at most once per call.
  Map<int, String> readPages(String bookId, Iterable<int> pages);
}

/// A book's committed batches, searchable pages, and whether it is complete.
typedef BookState = ({Set<int> batches, int pages, bool complete});

/// Where an index stores one book's batches. Each call completes once the
/// write is committed.
abstract interface class PageWriter {
  /// The book's state before this run, or null when it has no batches.
  Future<BookState?> start();

  /// Stores the pages of [raw] with text as batch [batch], numbered from
  /// [firstPage], and returns the book's state after the commit.
  Future<BookState> putBatch(int batch, int firstPage, List<String> raw);

  /// Marks the book complete if all its batches are present, and returns
  /// its state.
  Future<BookState?> finish();

  /// Releases the writer.
  void close();
}

/// The pages of [raw] that have text, numbered from [firstPage].
List<(int, NormalizedPageText)> pagesWithText(
  int firstPage,
  List<String> raw,
) => [
  for (final (i, text) in raw.indexed)
    if (normalizePdfPageText(text) case final page when page.text.isNotEmpty)
      (firstPage + i, page),
];

/// [state] as progress for a book of [pageCount] pages.
PdfIndexProgress progressOf(BookState? state, int pageCount) {
  if (state == null) {
    return PdfIndexProgress(
      pagesRead: 0,
      searchablePages: 0,
      pageCount: pageCount,
      complete: false,
    );
  }
  return PdfIndexProgress(
    pagesRead: state.complete
        ? pageCount
        : state.batches.fold(0, (n, b) => n + _pageRange(b, pageCount).length),
    searchablePages: state.pages,
    pageCount: pageCount,
    complete: state.complete,
  );
}

/// Reads [source] into [writer], resuming from its committed batches.
Stream<PdfIndexProgress> indexPages(
  PdfTextSource source,
  PageWriter writer,
) async* {
  try {
    final pageCount = source.pageCount;
    var state = await writer.start();
    if (state != null && state.complete) {
      yield progressOf(state, pageCount);
      return;
    }
    // An empty book still commits batch 0, so it can be finished.
    final batchCount = pageCount == 0
        ? 1
        : (pageCount - 1) ~/ PdfPageIndex.batchSize + 1;
    // A batch write can find an earlier batch damaged and drop it, which
    // leaves the book unfinished; the next pass writes it again.
    for (var pass = 1; ; pass++) {
      final committed = {...?state?.batches};
      for (var batch = 0; batch < batchCount; batch++) {
        if (committed.contains(batch)) continue;
        final pages = _pageRange(batch, pageCount);
        final raw = [for (final page in pages) await source.loadPageText(page)];
        state = await writer.putBatch(batch, pages.firstOrNull ?? 1, raw);
        yield progressOf(state, pageCount);
      }
      state = await writer.finish();
      if (state != null && state.complete) {
        yield progressOf(state, pageCount);
        return;
      }
      if (pass == 3) {
        throw StateError(
          'Could not complete the book: its batches kept being lost',
        );
      }
    }
  } finally {
    writer.close();
  }
}

List<int> _pageRange(int batch, int pageCount) {
  final first = batch * PdfPageIndex.batchSize + 1;
  final last = (first + PdfPageIndex.batchSize - 1).clamp(0, pageCount);
  return [for (var page = first; page <= last; page++) page];
}

final class _MemoryPageIndex implements PdfPageIndex {
  _MemoryPageIndex({Tokenizer? tokenizer})
    : _db = Searchlight.create(
        tokenizer:
            tokenizer ?? Tokenizer(stemming: true, useDefaultStopWords: true),
        schema: Schema({
          'kind': const TypedField(SchemaType.enumType),
          'bookId': const TypedField(SchemaType.enumType),
          'page': const TypedField(SchemaType.number),
          'text': const TypedField(SchemaType.string),
          'alt': const TypedField(SchemaType.string),
        }),
      );

  final Searchlight _db;
  final _books = <String, _MemoryBook>{};

  @override
  late final Retriever retriever = Retriever.records(
    _db,
    group: 'bookId',
    kind: 'kind',
    page: 'page',
  );

  @override
  Stream<PdfIndexProgress> index(
    PdfTextSource source, {
    required String bookId,
  }) => indexPages(source, _MemoryWriter(this, bookId));

  @override
  PdfIndexProgress progress(String bookId, {required int pageCount}) =>
      progressOf(_books[bookId]?.state, pageCount);

  @override
  Set<String> get bookIds => {..._books.keys};

  @override
  bool get needsRebuild => false;

  @override
  void remove(String bookId) {
    final book = _books.remove(bookId);
    if (book == null) return;
    book.pages.forEach(_db.remove);
  }

  @override
  void refresh() {}

  @override
  Map<String, String>? pageText(String bookId, int page) {
    final data = _db.getById(_id(bookId, page))?.toMap();
    if (data == null) return null;
    return {'text': data['text']! as String, 'alt': data['alt']! as String};
  }

  @override
  List<int> pages(String bookId) => [
    for (final id in _books[bookId]?.pages ?? const <String>[])
      _db.getById(id)!.toMap()['page']! as int,
  ]..sort();

  @override
  Map<int, String> readPages(String bookId, Iterable<int> pages) => {
    for (final page in {...pages}.toList()..sort())
      if (pageText(bookId, page) case {'text': final text}) page: text,
  };

  static String _id(String bookId, int page) => 'page:$bookId:$page';
}

final class _MemoryBook {
  final batches = <int>{};
  final pages = <String>[];
  var complete = false;

  BookState get state =>
      (batches: {...batches}, pages: pages.length, complete: complete);
}

final class _MemoryWriter implements PageWriter {
  _MemoryWriter(this._index, this._bookId);

  final _MemoryPageIndex _index;
  final String _bookId;
  _MemoryBook? _book;

  // The book this run writes. A run whose book was removed fails instead
  // of writing into a new one that lacks the earlier batches.
  _MemoryBook _current() {
    final book = _book ??= _index._books.putIfAbsent(_bookId, _MemoryBook.new);
    if (!identical(_index._books[_bookId], book)) {
      throw StateError('Book $_bookId was removed while it was indexed');
    }
    return book;
  }

  @override
  Future<BookState?> start() async {
    _book = _index._books[_bookId];
    return _book?.state;
  }

  @override
  Future<BookState> putBatch(int batch, int firstPage, List<String> raw) async {
    final book = _current();
    for (final (number, text) in pagesWithText(firstPage, raw)) {
      final id = _MemoryPageIndex._id(_bookId, number);
      _index._db.insert({
        'id': id,
        'kind': 'page',
        'bookId': _bookId,
        'page': number,
        'text': text.text,
        'alt': text.alt,
      });
      book.pages.add(id);
    }
    book.batches.add(batch);
    return book.state;
  }

  @override
  Future<BookState?> finish() async {
    final book = _current();
    book.complete = true;
    return book.state;
  }

  @override
  void close() {}
}
