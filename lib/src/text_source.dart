/// Raw text of a PDF's pages, as a PDF engine extracts it.
///
/// Implement this over the engine the app uses (pdfrx, pdfium, ...). The
/// caller owns the source and closes the document.
abstract interface class PdfTextSource {
  /// Number of pages in the document.
  int get pageCount;

  /// Raw text of page [pageNumber] (1-based); empty for a page without text.
  Future<String> loadPageText(int pageNumber);
}
