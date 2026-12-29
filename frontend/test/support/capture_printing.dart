// What a screen hands to the printer, instead of a print dialog.
// ignore_for_file: implementation_imports
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';

class CapturePrinting extends PrintingPlatform {
  /// The one that printing goes to from now on.
  factory CapturePrinting.install() {
    final it = CapturePrinting._();
    PrintingPlatform.instance = it;
    return it;
  }

  CapturePrinting._();

  Uint8List? bytes;

  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback onLayout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper, [
    bool windowsModernDialog = false,
  ]) async {
    bytes = await onLayout(format);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
