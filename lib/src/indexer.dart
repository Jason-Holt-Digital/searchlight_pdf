import 'dart:async';
import 'dart:isolate';

import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/src/page_text.dart';
import 'package:searchlight_pdf/src/text_source.dart';

/// How far a [PdfBookIndexer] run has got.
final class PdfIndexProgress {
  const PdfIndexProgress._({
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

  /// Whether the book's batches are merged and its group is complete.
  final bool complete;
}

/// Indexes a PDF's pages into a [DiskCollection] in batches of [batchSize]
/// pages, one group per book.
///
/// Each batch is read from the [PdfTextSource] on the calling isolate, then
/// normalized and written as one batch segment on a short-lived isolate, so
/// the caller never blocks on analysis or file I/O. A committed batch is
/// searchable at once. When every batch is in, the batches are merged and
/// the group is complete.
///
/// A run that stops early, because the subscription was cancelled, the
/// source threw, or the process died, resumes from the committed batches
/// on the next run. Which books to index, when, and whether to remove a
/// group or rebuild after [DiskCollection.needsRebuild] stay with the app.
final class PdfBookIndexer {
  /// Creates an indexer that writes to the collection in [directory],
  /// analyzing text with [tokenizer] (the [DiskCollection] default when
  /// null). Open that collection with the same tokenizer to search it.
  PdfBookIndexer(this.directory, {this.tokenizer});

  /// Pages per batch segment. Fixed, so a resumed run maps each committed
  /// batch number to the same pages.
  static const batchSize = 32;

  /// The collection folder.
  final String directory;

  /// The analyzer for indexed text.
  final Tokenizer? tokenizer;

  /// Indexes [source] into group [bookId], skipping committed batches, and
  /// emits progress after each batch and once more when the group is
  /// complete. A complete group is left as it is.
  ///
  /// Cancelling the subscription stops after the current batch commits.
  Stream<PdfIndexProgress> index(
    PdfTextSource source, {
    required String bookId,
  }) async* {
    final pageCount = source.pageCount;
    final replies = ReceivePort();
    final inbox = StreamIterator(replies);
    final worker = await Isolate.spawn(
      _work,
      (replies.sendPort, directory, tokenizer, bookId),
      onExit: replies.sendPort,
      onError: replies.sendPort,
    );
    // The worker never replies null, so null is its exit message. An error
    // it did not catch arrives as [error, stack] before that.
    Future<T> reply<T>() async {
      if (!await inbox.moveNext() || inbox.current == null) {
        throw StateError('the indexing isolate exited without replying');
      }
      if (inbox.current case [final error, final stack]) {
        throw RemoteError('$error', '$stack');
      }
      return inbox.current as T;
    }

    try {
      final (requests, group) = await reply<(SendPort, DiskGroup?)>();
      if (group != null && group.complete) {
        yield PdfIndexProgress._(
          pagesRead: pageCount,
          searchablePages: group.pages,
          pageCount: pageCount,
          complete: true,
        );
        return;
      }
      var committed = {...?group?.batches};
      // An empty book still commits batch 0, so it can be finished.
      final batchCount = pageCount == 0 ? 1 : (pageCount - 1) ~/ batchSize + 1;
      var searchablePages = group?.pages ?? 0;
      // A batch write can find an earlier batch damaged and drop it, which
      // leaves the group unfinished; the next pass writes it again.
      for (var pass = 1; ; pass++) {
        var pagesRead = 0;
        for (final batch in committed) {
          pagesRead += _pageRange(batch, pageCount).length;
        }
        for (var batch = 0; batch < batchCount; batch++) {
          if (committed.contains(batch)) continue;
          final pages = _pageRange(batch, pageCount);
          final raw = [
            for (final page in pages) await source.loadPageText(page),
          ];
          requests.send((batch, pages.firstOrNull ?? 1, raw));
          searchablePages += await reply<int>();
          pagesRead += pages.length;
          yield PdfIndexProgress._(
            pagesRead: pagesRead,
            searchablePages: searchablePages,
            pageCount: pageCount,
            complete: false,
          );
        }
        requests.send(null);
        final finished = await reply<DiskGroup?>();
        if (finished != null && finished.complete) {
          yield PdfIndexProgress._(
            pagesRead: pageCount,
            searchablePages: finished.pages,
            pageCount: pageCount,
            complete: true,
          );
          return;
        }
        if (pass == 3) {
          throw StateError(
            'Could not complete $bookId: its batches kept being lost',
          );
        }
        committed = {...?finished?.batches};
        searchablePages = finished?.pages ?? 0;
      }
    } finally {
      // Between batches the worker is idle, so killing it never interrupts
      // a write.
      replies.close();
      worker.kill();
    }
  }

  // The worker keeps one collection for the whole run. Opening one per
  // batch rebuilt its readers and analyzer caches each time, which raised
  // peak RSS by about 18 MB on a 663-page book.
  static void _work((SendPort, String, Tokenizer?, String) args) {
    final (replies, directory, tokenizer, bookId) = args;
    final collection = DiskCollection.open(directory, tokenizer: tokenizer);
    final requests = ReceivePort();
    replies.send((requests.sendPort, collection.groups[bookId]));
    requests.listen((message) {
      if (message case (
        final int batch,
        final int firstPage,
        final List<String> raw,
      )) {
        replies.send(_putBatch(collection, bookId, batch, firstPage, raw));
      } else {
        collection.finishGroup(bookId);
        final group = collection.groups[bookId];
        replies.send(group);
        if (group != null && group.complete) requests.close();
      }
    });
  }

  // Writes the pages of [raw] that have text, numbered from [firstPage], and
  // returns how many there were.
  static int _putBatch(
    DiskCollection collection,
    String bookId,
    int batch,
    int firstPage,
    List<String> raw,
  ) {
    final pages = <DiskPage>[];
    for (final (i, text) in raw.indexed) {
      final normalized = normalizePdfPageText(text);
      if (normalized.text.isEmpty) continue;
      pages.add(
        DiskPage(firstPage + i, {
          'text': normalized.text,
          'alt': normalized.alt,
        }),
      );
    }
    collection.putBatch(bookId, batch, pages);
    return pages.length;
  }

  static List<int> _pageRange(int batch, int pageCount) {
    final first = batch * batchSize + 1;
    final last = (first + batchSize - 1).clamp(0, pageCount);
    return [for (var page = first; page <= last; page++) page];
  }
}
