import 'dart:async';
import 'dart:isolate';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/src/page_index.dart';
import 'package:searchlight_pdf/src/text_source.dart';

/// A [PdfPageIndex] over a [DiskCollection] in [directory].
PdfPageIndex openDiskPageIndex(String directory, Tokenizer? tokenizer) =>
    _DiskPageIndex(directory, tokenizer);

final class _DiskPageIndex implements PdfPageIndex {
  _DiskPageIndex(this._directory, this._tokenizer)
    : _collection = DiskCollection.open(_directory, tokenizer: _tokenizer);

  final String _directory;
  final Tokenizer? _tokenizer;
  final DiskCollection _collection;

  @override
  late final Retriever retriever = Retriever.pages(_collection);

  @override
  Stream<PdfIndexProgress> index(
    PdfTextSource source, {
    required String bookId,
  }) => indexPages(source, _IsolateWriter(this, bookId));

  @override
  PdfIndexProgress progress(String bookId, {required int pageCount}) =>
      progressOf(_state(_collection.groups[bookId]), pageCount);

  @override
  Set<String> get bookIds => {..._collection.groups.keys};

  @override
  bool get needsRebuild => _collection.needsRebuild;

  @override
  void remove(String bookId) => _collection.removeGroup(bookId);

  @override
  void refresh() => _collection.refresh();

  @override
  Map<String, String>? pageText(String bookId, int page) =>
      _collection.pageText(bookId, page);

  @override
  List<int> pages(String bookId) => _collection.pageNumbers(bookId);

  @override
  Map<int, String> readPages(String bookId, Iterable<int> pages) => {
    for (final MapEntry(key: page, value: fields)
        in _collection.readPages(bookId, pages).entries)
      page: fields['text'] ?? '',
  };
}

BookState? _state(DiskGroup? group) => group == null
    ? null
    : (
        batches: {...group.batches},
        pages: group.pages,
        complete: group.complete,
      );

// Writes one book's batches on an isolate that keeps one collection open
// for the whole run. Opening one per batch rebuilt its readers and
// analyzer caches each time, which raised peak RSS by about 18 MB on a
// 663-page book. After each commit the index's own collection is
// refreshed, so its search and progress see the new pages.
final class _IsolateWriter implements PageWriter {
  _IsolateWriter(this._index, this._bookId);

  final _DiskPageIndex _index;
  final String _bookId;
  // Opened in start, so an index stream nobody listens to holds no port.
  ReceivePort? _replies;
  late StreamIterator<Object?> _inbox;
  Isolate? _worker;
  late SendPort _requests;

  // The worker never replies null, so null is its exit message. An error
  // it did not catch arrives as [error, stack] before that.
  Future<T> _reply<T>() async {
    if (!await _inbox.moveNext() || _inbox.current == null) {
      throw StateError('the indexing isolate exited without replying');
    }
    if (_inbox.current case [final error, final stack]) {
      throw RemoteError('$error', '$stack');
    }
    return _inbox.current as T;
  }

  @override
  Future<BookState?> start() async {
    final replies = _replies = ReceivePort();
    _inbox = StreamIterator(replies);
    _worker = await Isolate.spawn(
      _work,
      (replies.sendPort, _index._directory, _index._tokenizer, _bookId),
      onExit: replies.sendPort,
      onError: replies.sendPort,
    );
    final (requests, state) = await _reply<(SendPort, BookState?)>();
    _requests = requests;
    _index._collection.refresh();
    return state;
  }

  @override
  Future<BookState> putBatch(int batch, int firstPage, List<String> raw) async {
    _requests.send((batch, firstPage, raw));
    final state = await _reply<BookState>();
    _index._collection.refresh();
    return state;
  }

  @override
  Future<BookState?> finish() async {
    _requests.send(null);
    final state = await _reply<BookState?>();
    _index._collection.refresh();
    return state;
  }

  // Between batches the worker is idle, so killing it never interrupts a
  // write.
  @override
  void close() {
    _replies?.close();
    _worker?.kill();
  }

  static void _work((SendPort, String, Tokenizer?, String) args) {
    final (replies, directory, tokenizer, bookId) = args;
    final collection = DiskCollection.open(directory, tokenizer: tokenizer);
    final requests = ReceivePort();
    replies.send((requests.sendPort, _state(collection.groups[bookId])));
    requests.listen((message) {
      if (message case (
        final int batch,
        final int firstPage,
        final List<String> raw,
      )) {
        collection.putBatch(bookId, batch, [
          for (final (page, text) in pagesWithText(firstPage, raw))
            DiskPage(page, {'text': text.text, 'alt': text.alt}),
        ]);
        replies.send(_state(collection.groups[bookId]));
      } else {
        collection.finishGroup(bookId);
        final state = _state(collection.groups[bookId]);
        replies.send(state);
        if (state != null && state.complete) requests.close();
      }
    });
  }
}
