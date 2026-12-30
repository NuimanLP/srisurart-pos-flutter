// Add a product by photo (owner 2026-12-29): the camera opens, one box is
// photographed from up to four sides, and while the AI reads name, brand, kind
// and car off all of them the clerk gives what only a person knows — price and
// count, on a big pad. One card to look at, บันทึก, and the camera is there
// again for the next box.
//
// Rules held here:
//  • the part number comes from a barcode (live or in a photo) or from typing,
//    never from the AI;
//  • what a person filled in is never replaced ([ProductDraft]);
//  • everything about one box — photos, codes, answers still on the way — lives
//    in one [_Part]. The next box gets a new one, so nothing late can reach it;
//  • one camera for the whole session ([PhotoCameraSession]): it goes off when
//    the flow closes, the app is hidden or the session ends (the login route
//    takes the pages under this one away, and this one with them).
//
// Thai strings: agent ร่าง — owner approval, unless they exist elsewhere.

import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart' show CameraPreview;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/products_repository.dart';
import '../../domain/models/product_draft.dart';
import '../widgets/app_button.dart';
import '../widgets/category_label.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/number_pad.dart';
import '../widgets/photo_camera_session.dart';
import '../widgets/photo_code_reader.dart';
import '../widgets/product_image_editor.dart';
import '../widgets/stock_block.dart';

/// The contract's limit for one question to the AI.
const _maxShots = 4;
const _wide = 720.0;

/// Longest the shrink of one photo may take. Not final: for tests.
@visibleForTesting
Duration photoShrinkTimeout = productPhotoProcessTimeout;

/// When a reading that is still running is called slow. Not final: for tests.
@visibleForTesting
Duration aiSlowAfter = const Duration(seconds: 8);

/// Opens the form with [draft]; resolves with the product it saved, or null.
typedef OpenProductForm =
    Future<ProductRow?> Function({
      required ProductDraft draft,
      required String partNo,
      Uint8List? picture,
    });

class AddByPhotoPage extends StatefulWidget {
  const AddByPhotoPage({
    super.key,
    required this.products,
    required this.categories,
    required this.openForm,
    required this.openExisting,
    required this.onPictureLost,
    this.draft,
    this.picture,
  });

  /// The shop's products: a code that exists is answered at once.
  final List<ProductRow> products;
  final List<String> categories;
  final OpenProductForm openForm;
  final Future<void> Function(ProductRow product) openExisting;

  /// A picture that failed after this page was closed.
  final void Function(ProductRow product) onPictureLost;

  /// What is filled in already (from the form, or the code searched for).
  final ProductDraft? draft;

  /// A picture chosen in the form: the first photo.
  final Uint8List? picture;

  @override
  State<AddByPhotoPage> createState() => _AddByPhotoPageState();
}

class _Shot {
  _Shot(this.view, this._live);

  /// The photo as taken, then the shrunk one.
  Uint8List view;

  /// In view right at the shutter; used when the photo itself shows no code.
  final Set<String> _live;
  Set<String> read = const {};
  Set<String> get codes => read.isNotEmpty ? read : _live;

  /// The shrunk photo; null when it could not be made.
  late final Future<Uint8List?> jpeg;
}

/// One box in the hand.
class _Part {
  _Part(this.draft);

  final ProductDraft draft;

  /// The first is the product's picture.
  final shots = <_Shot>[];

  /// Read at the barcode step, without a photo.
  Set<String> scanned = const {};

  /// The code chosen from several.
  String? picked;

  /// The photos of the last question to the AI.
  List<_Shot> asked = const [];
  bool reading = false;
  bool slow = false;
  bool nothingRead = false;
  String? aiError;
  Completer<void>? _question;

  /// Product id and pieces already sent for it without a clear answer: only the
  /// same number can be sent again (the same key), never another.
  (String, int)? stockSent;
  final action = Object();

  Set<String> get codes => {for (final s in shots) ...s.codes, ...scanned};

  /// Typed or scanned for this box, else the one code on its photos.
  String get code {
    final typed = draft[ProductField.partNo];
    final codes = this.codes;
    if (typed.isNotEmpty) return typed;
    if (codes.contains(picked)) return picked!;
    return codes.length == 1 ? codes.single : '';
  }

  bool get codeFromBarcode => code.isNotEmpty && codes.contains(code);

  /// Ends the question on the wire; its answer is not looked at.
  Completer<void> newQuestion() {
    stopReading();
    return _question = Completer<void>();
  }

  void stopReading() {
    _question?.complete();
    _question = null;
    reading = false;
  }

  bool isAsking(Completer<void> question) => identical(_question, question);
}

enum _Step {
  camera,
  text,
  category,
  price,
  count,
  cost,
  pickCode,
  code,
  exists,
  addStock,
  card,
}

class _AddByPhotoPageState extends State<AddByPhotoPage> {
  late var _part = _Part(widget.draft ?? ProductDraft());
  var _step = _Step.camera;

  /// The field of [_Step.text].
  var _field = ProductField.nameTH;
  final _before = <(_Step, ProductField)>[];

  late final _camera = PhotoCameraSession()..addListener(_cameraChanged);
  final _live = LiveCodes();

  /// One decode at a time: on Safari two can kill the tab.
  final _shrinks = PhotoShrinkQueue();
  late final _known = List.of(widget.products);

  /// Null until the server answered. A shot taken before that is not lost.
  bool? _aiOn;
  late final Future<void> _aiAsked;
  bool _storesPictures = false;

  int _added = 0;
  String? _savedNote;
  String? _cameraNote;
  bool _photographed = false;
  bool _busy = false;
  String? _saveError;

  /// Products saved without their picture.
  final _failed = <(ProductRow, Uint8List)>[];

  ProductsRepository get _repo => context.read<ProductsRepository>();
  ProductDraft get _draft => _part.draft;
  bool get _onCamera => _step == _Step.camera || _step == _Step.code;

  @override
  void initState() {
    super.initState();
    _camera; // opens now
    _live.addListener(_liveChanged);
    _aiAsked = _loadAi();
    _loadPictures();
    if (widget.picture case final picture?) _addShot(picture, const {});
  }

  Future<void> _loadAi() async {
    final on = await _repo.isAiSuggestionEnabled();
    if (mounted) setState(() => _aiOn = on);
  }

  Future<void> _loadPictures() async {
    final owner = isShopOwner(context);
    final urls = await _repo.getImageUrls();
    if (mounted) setState(() => _storesPictures = owner && urls != null);
  }

  @override
  void dispose() {
    _part.stopReading();
    _live.dispose();
    _camera.dispose();
    super.dispose();
  }

  // ── Camera and codes ──────────────────────────────────────────────────────

  void _cameraChanged() {
    setState(() {});
    _watch();
  }

  /// Live reading (and a moving picture) only while a camera step shows it.
  void _watch() {
    _live.on = _onCamera && _camera.live != null && !_camera.shooting;
    _camera.quiet = !_onCamera;
  }

  void _liveChanged() {
    if (!mounted) return;
    if (_step == _Step.code && _live.codes.isNotEmpty) {
      _part.scanned = _live.codes;
      _next();
    } else {
      setState(() {});
    }
  }

  Future<void> _shoot() async {
    final live = _live.atShutter;
    final part = _part;
    final forCode = _step == _Step.code;
    setState(() => _cameraNote = null);
    try {
      await _camera.shoot((photo) async {
        if (!forCode) return _addShot(photo, live);
        // The barcode step only wants the code, not another photo.
        final read = await codesInPhoto(photo);
        if (!mounted || part != _part || _step != _Step.code) return;
        part.scanned = read.isNotEmpty ? read : live;
        if (part.scanned.isNotEmpty) {
          _next();
        } else {
          setState(() => _cameraNote = 'ยังอ่านไม่ได้ ขยับเข้าใกล้อีกนิด');
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _cameraNote = 'ถ่ายไม่สำเร็จ ลองกดอีกครั้ง');
      }
    }
  }

  Future<void> _pick() async {
    final part = _part;
    setState(() => _cameraNote = null);
    final List<Uint8List> photos;
    try {
      photos = await productPhotosPicker(_maxShots - part.shots.length);
    } catch (e) {
      if (mounted) {
        setState(
          () => _cameraNote = ServerErrorResolver.resolveCounterError(e),
        );
      }
      return;
    }
    // The picker may answer long after the box was put away (iOS).
    if (!mounted || part != _part) return;
    for (final photo in photos.take(_maxShots - part.shots.length)) {
      _addShot(photo, const {});
    }
  }

  void _addShot(Uint8List photo, Set<String> live) {
    final part = _part;
    final shot = _Shot(photo, live);
    shot.jpeg = _shrinks
        .run(photo, (photo) async {
          // At full size: a small barcode does not survive the shrink.
          shot.read = await codesInPhoto(photo);
          if (mounted) setState(() {});
          return productPhotoShrinker(photo);
        })
        .timeout(photoShrinkTimeout)
        .then<Uint8List?>(
          (jpeg) {
            shot.view = jpeg;
            if (mounted) setState(() {});
            // Read after ต่อไป: the barcode step is not needed any more.
            if (mounted && part == _part && _step == _Step.code) _codeArrived();
            return jpeg;
          },
          onError: (Object e) {
            part.shots.remove(shot);
            if (mounted && part == _part) {
              setState(
                () => _cameraNote = e is TimeoutException
                    ? productPhotoTimeoutMessage
                    : ServerErrorResolver.resolveCounterError(e),
              );
            }
            return null;
          },
        );
    setState(() {
      part.shots.add(shot);
      _photographed = true;
      _savedNote = null;
    });
  }

  void _codeArrived() {
    if (_part.codes.isNotEmpty) _next();
  }

  Future<void> _look(_Shot shot) async {
    final part = _part;
    final main = part.shots.first == shot;
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => Dialog(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: InteractiveViewer(child: _photo(shot.view)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  AppButton.secondary(
                    key: const Key('shot-remove'),
                    label: 'ลบรูปนี้',
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                  if (!main && _storesPictures)
                    AppButton.secondary(
                      key: const Key('shot-main'),
                      label: 'ใช้เป็นรูปสินค้า',
                      onPressed: () => Navigator.of(context).pop(true),
                    ),
                  AppButton(
                    label: 'ปิด',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted || part != _part) return;
    setState(() {
      part.shots.remove(shot);
      if (choice) part.shots.insert(0, shot);
    });
    // Off the card, the AI's words about a removed photo go with it.
    if (!_onCamera) unawaited(_ask());
  }

  // ── The AI ────────────────────────────────────────────────────────────────

  /// Asks about all photos of this box in one go, once per set of photos.
  Future<void> _ask({bool again = false}) async {
    final part = _part;
    final shots = [...part.shots];
    if (!again && setEquals(shots.toSet(), part.asked.toSet())) return;
    final question = part.newQuestion();
    setState(() {
      if (part.asked.any((s) => !shots.contains(s))) part.draft.clearAi();
      part
        ..asked = shots
        ..reading = shots.isNotEmpty && _aiOn != false
        ..slow = false
        ..nothingRead = false
        ..aiError = null;
    });
    if (!part.reading) return;
    final slow = Timer(aiSlowAfter, () {
      if (mounted) setState(() => part.slow = true);
    });
    try {
      await _aiAsked;
      final jpegs = [for (final s in shots) ?await s.jpeg];
      if (!mounted || !part.isAsking(question)) return;
      if (_aiOn != true || jpegs.isEmpty) return;
      final answer = await _repo.suggestFromPhotos(
        jpegs,
        abort: question.future,
      );
      if (!part.isAsking(question)) return;
      if (answer.isEmpty) {
        part.nothingRead = true;
      } else {
        part.draft.applyAi(answer, widget.categories);
      }
    } catch (e) {
      if (!mounted || !part.isAsking(question)) return;
      setState(() {
        if (e is PosException && e.code == 'AI_DISABLED') {
          _aiOn = false;
        } else {
          part.aiError = ServerErrorResolver.resolveCounterError(e);
        }
      });
    } finally {
      slow.cancel();
      if (part.isAsking(question)) part.reading = false;
      if (mounted) setState(() {});
    }
  }

  // ── Steps ─────────────────────────────────────────────────────────────────

  ProductRow? get _existing {
    final code = _part.code.toLowerCase();
    return code.isEmpty
        ? null
        : _known.where((p) => p.partNo.toLowerCase() == code).firstOrNull;
  }

  void _go(_Step step, {ProductField? field}) {
    _before.add((_step, _field));
    _show(step, field ?? _field);
  }

  void _show(_Step step, ProductField field) {
    setState(() {
      _step = step;
      _field = field;
      _saveError = null;
      _cameraNote = null;
    });
    _watch();
  }

  void _back() {
    if (_busy) return;
    if (_before.isEmpty) {
      unawaited(_close());
      return;
    }
    final (step, field) = _before.removeLast();
    _show(step, field);
  }

  /// The first thing about this box that is still open, else the card.
  void _next() {
    final step = switch (null) {
      _ when _existing != null => _Step.exists,
      _ when _aiOn == false && _draft.shownName.isEmpty => _Step.text,
      _ when _draft.price == null => _Step.price,
      _ when _draft.stock == null => _Step.count,
      _ when _part.code.isEmpty =>
        _part.codes.length > 1 ? _Step.pickCode : _Step.code,
      _ => _Step.card,
    };
    // The card is where every correction comes back to: nothing before it.
    if (step == _Step.card) {
      _before
        ..clear()
        ..add((_Step.camera, _field));
    }
    _go(step, field: ProductField.nameTH);
  }

  void _photosDone() {
    unawaited(_ask());
    _next();
  }

  void _newPart() {
    _part.stopReading();
    _part = _Part(ProductDraft());
    _before.clear();
    _live.on = false; // a code of the box before is not in view any more
    _show(_Step.camera, _field);
  }

  Future<void> _close() async {
    if (_busy) return;
    final untouched = _part.shots.isEmpty && !_part.draft.touched;
    if (!untouched &&
        !await showConfirm(
          context,
          'ทิ้งสินค้านี้ไหม',
          'รูปและข้อมูลของชิ้นนี้จะหาย',
          confirmLabel: 'ทิ้ง',
          cancelLabel: 'กลับไปทำต่อ',
        )) {
      return;
    }
    if (!mounted) return;
    if (_failed.isNotEmpty &&
        !await showConfirm(
          context,
          'รูป ${_failed.length} ชิ้นยังไม่ขึ้น',
          'สินค้าบันทึกแล้ว เพิ่มรูปทีหลังได้ที่ แก้ไขสินค้า',
          confirmLabel: 'ปิดเลย',
          cancelLabel: 'กลับไป',
        )) {
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  // ── Saving ────────────────────────────────────────────────────────────────

  Future<void> _save() async {
    if (_busy) return;
    final part = _part;
    final zeros = [
      if (_draft.price == 0) '• ราคาขาย ฿0',
      if (_draft.stock == 0) '• สต็อก 0 ชิ้น',
    ];
    setState(() {
      _busy = true;
      _saveError = null;
    });
    try {
      // The form's own question (products_screen).
      if (zeros.isNotEmpty &&
          !await showConfirm(
            context,
            'ยังไม่ได้ใส่ข้อมูลบางช่อง',
            '${zeros.join('\n')}\n\nบันทึกแบบนี้เลยไหม',
            confirmLabel: 'บันทึกเลย',
            cancelLabel: 'กลับไปแก้',
          )) {
        return;
      }
      if (!mounted) return;
      part.stopReading(); // an answer from here on would be saved unseen
      final saved = await _repo.add(
        part.draft.toCompanion().copyWith(partNo: Value(part.code)),
      );
      if (!mounted) return;
      if (saved == null) {
        await _codeTaken('รหัส "${part.code}" มีอยู่แล้วในระบบ');
        return;
      }
      if (_storesPictures && part.shots.isNotEmpty) {
        unawaited(_upload(saved, part.shots.first.jpeg));
      }
      _done(saved);
    } catch (e) {
      final error = ServerErrorResolver.resolveCounterError(e);
      if (e is PosException && e.code == 'DUPLICATE_PART_NO' ||
          e is PosException && e.code == 'ADD_MAY_HAVE_SAVED') {
        await _codeTaken(error);
      } else if (mounted) {
        setState(() => _saveError = error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The code exists — perhaps from this very tap, whose answer was lost: shows
  /// the product as the shop has it now, and [why].
  Future<void> _codeTaken(String why) async {
    await _reload();
    if (!mounted) return;
    if (_existing != null) _next(); // clears the error of the step before
    setState(() => _saveError = why);
  }

  void _done(ProductRow saved) {
    _known.add(saved);
    _added++;
    _savedNote =
        'บันทึก ${saved.nameTH.isEmpty ? saved.name : saved.nameTH} แล้ว';
    _newPart();
  }

  /// Never fails: it follows a write that went through, and an error here would
  /// read as one of that write, to be sent again.
  Future<void> _reload() async {
    try {
      final all = await _repo.getAll();
      _known
        ..clear()
        ..addAll(all);
    } catch (_) {
      // The list from before still answers "exists".
    }
  }

  /// In the background: the product is saved, only its picture is on the way.
  Future<void> _upload(ProductRow product, Future<Uint8List?> picture) async {
    final repo = _repo;
    final lost = widget.onPictureLost;
    final jpeg = await picture;
    if (jpeg == null) {
      // This photo is no good; there is nothing to send again.
      if (!mounted) return lost(product);
      setState(
        () => _cameraNote =
            'รูปของ ${product.nameTH.isEmpty ? product.name : product.nameTH} '
            'ใช้ไม่ได้ เพิ่มรูปทีหลังได้ที่ แก้ไขสินค้า',
      );
      return;
    }
    try {
      await repo.setImage(product.id, jpeg);
    } catch (_) {
      // It may have landed anyway (a pull wrote its key meanwhile).
      if ((await repo.getById(product.id))?.imageKey != null) return;
      if (mounted) {
        setState(() => _failed.add((product, jpeg)));
      } else {
        lost(product);
      }
    }
  }

  void _retryPictures() {
    final again = [..._failed];
    setState(_failed.clear);
    for (final (product, jpeg) in again) {
      unawaited(_upload(product, Future.value(jpeg)));
    }
  }

  Future<void> _addStock(ProductRow product, int pieces) async {
    if (_busy || pieces <= 0) return;
    setState(() {
      _busy = true;
      _saveError = null;
    });
    _part.stockSent = (product.id, pieces);
    try {
      // As ปรับสต็อก does: the repository keeps the key until an answer came.
      await _repo.adjustStock(
        product.id,
        pieces,
        'adjustment-in',
        'Manual adjustment',
        action: _part.action,
      );
      await _reload();
      if (!mounted) return;
      _savedNote = 'เพิ่มสต็อก ${product.partNo} แล้ว $pieces ชิ้น';
      _newPart();
    } catch (e) {
      if (mounted) {
        setState(() => _saveError = ServerErrorResolver.resolveCounterError(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Another page over this one, which may want the camera for itself.
  Future<T?> _elsewhere<T>(Future<T?> Function() open) async {
    _camera.stop();
    final result = await open();
    if (mounted) unawaited(_camera.start());
    return result;
  }

  Future<void> _openForm() async {
    if (_busy) return;
    final part = _part;
    Uint8List? picture;
    if (_storesPictures && part.shots.isNotEmpty) {
      setState(() => _busy = true); // a second tap opens no second form
      picture = await part.shots.first.jpeg;
      if (!mounted) return;
      setState(() => _busy = false);
    }
    final saved = await _elsewhere(
      () => widget.openForm(
        draft: part.draft,
        partNo: part.code,
        picture: picture,
      ),
    );
    if (saved != null && mounted) _done(saved);
  }

  Future<void> _openExisting(ProductRow product) async {
    await _elsewhere(() => widget.openExisting(product));
    await _reload();
    if (mounted) _newPart();
  }

  // ── Pages ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) _back();
    },
    child: Material(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Always in the tree, under the pages of the other steps: a video
          // element that leaves the document stops playing.
          ExcludeFocus(
            excluding: !_onCamera,
            child: ExcludeSemantics(
              excluding: !_onCamera,
              child: IgnorePointer(ignoring: !_onCamera, child: _cameraPage()),
            ),
          ),
          if (!_onCamera)
            KeyedSubtree(key: ValueKey((_step, _field)), child: _stepPage()),
        ],
      ),
    ),
  );

  Widget _photo(Uint8List bytes, {BoxFit fit = BoxFit.contain}) => Image.memory(
    bytes,
    fit: fit,
    gaplessPlayback: true,
    errorBuilder: (_, _, _) => const ColoredBox(color: AppColors.gray600),
  );

  /// The photos of this box, small; a tap looks at one.
  Widget _strip() => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final (i, shot) in _part.shots.indexed)
        Semantics(
          button: true,
          label: 'รูปที่ ${i + 1}',
          child: Material(
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              key: Key('shot-$i'),
              onTap: () => _look(shot),
              child: SizedBox.square(
                dimension: 56,
                child: _photo(shot.view, fit: BoxFit.cover),
              ),
            ),
          ),
        ),
    ],
  );

  /// Saved products whose picture is still missing.
  Widget _picturesNote() => Container(
    key: const Key('pictures-failed'),
    color: AppColors.low,
    padding: const EdgeInsets.only(left: 16),
    child: Row(
      children: [
        Expanded(
          child: Text(
            'รูป ${_failed.length} ชิ้นยังไม่ขึ้น',
            style: const TextStyle(
              color: AppColors.onLow,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        TextButton(
          key: const Key('pictures-retry'),
          style: TextButton.styleFrom(
            foregroundColor: AppColors.onLow,
            minimumSize: const Size(64, 48),
          ),
          onPressed: _retryPictures,
          child: const Text('ลองอีกครั้ง'),
        ),
      ],
    ),
  );

  Widget _topBar({required bool dark, String title = 'เพิ่มสินค้า'}) {
    final ink = dark ? AppColors.white : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
          child: Row(
            children: [
              IconButton(
                key: const Key('add-back'),
                tooltip: _before.isEmpty ? 'ปิด' : 'ย้อนกลับ',
                color: ink,
                icon: Icon(_before.isEmpty ? Icons.close : Icons.arrow_back),
                onPressed: _busy ? null : _back,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.name.copyWith(color: ink),
                ),
              ),
              if (_added > 0)
                Text(
                  'เพิ่มแล้ว $_added ชิ้น',
                  key: const Key('add-count'),
                  style: AppType.second.copyWith(
                    color: dark ? AppColors.gray300 : null,
                  ),
                ),
              // Out of the flow from any step, not only back.
              if (_before.isNotEmpty)
                IconButton(
                  key: const Key('add-close'),
                  tooltip: 'ปิด',
                  color: ink,
                  icon: const Icon(Icons.close),
                  onPressed: _busy ? null : _close,
                ),
            ],
          ),
        ),
        if (_failed.isNotEmpty) _picturesNote(),
      ],
    );
  }

  Widget _cameraPage() {
    final live = _camera.live;
    final error = _camera.error;
    final forCode = _step == _Step.code;
    final codes = _live.codes;
    final shots = _part.shots;
    final full = shots.length >= _maxShots;
    final canShoot = live != null && !_camera.shooting && (forCode || !full);

    final Widget view;
    if (error != null) {
      view = _cameraError(error);
    } else if (live != null) {
      // The web's video covers the box it gets, so it may fill the screen
      // whichever way up the browser says the tablet is.
      view = kIsWeb ? live.buildPreview() : Center(child: CameraPreview(live));
    } else {
      view = const Center(
        child: CircularProgressIndicator(color: AppColors.white),
      );
    }

    final hint = forCode
        ? 'หันบาร์โค้ดมาที่กล้อง'
        : full
        ? 'ครบ $_maxShots รูปแล้ว'
        : shots.isEmpty
        ? 'ถ่ายด้านที่เห็นชื่อกับบาร์โค้ด'
        : 'ถ่ายอีกด้านได้ เช่น ฉลากหรือด้านหลัง';
    final second = switch (null) {
      _ when _cameraNote != null => _cameraNote,
      _ when forCode => 'อ่านได้แล้วไปต่อเอง',
      // The AI does not notice photos of two different things.
      _ when shots.isNotEmpty => 'ทุกรูปต้องเป็นสินค้าชิ้นเดียวกัน',
      _ when _savedNote != null => _savedNote,
      _ when !_photographed && _aiOn != false =>
        'AI นอกแอปจะอ่านรูปนี้ ถ่ายเฉพาะสินค้า ไม่ถ่ายใบเสร็จหรือคน',
      _ => null,
    };

    return ColoredBox(
      color: AppColors.navyDeep,
      child: SafeArea(
        child: Column(
          children: [
            Offstage(offstage: !_onCamera, child: _topBar(dark: true)),
            Expanded(
              child: ClipRect(
                child: ColoredBox(
                  color: AppColors.black,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      view,
                      if (codes.isNotEmpty)
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: _seenCode(codes),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Offstage(
              offstage: !_onCamera,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: Column(
                      children: [
                        Text(
                          hint,
                          textAlign: TextAlign.center,
                          style: AppType.name.copyWith(color: AppColors.white),
                        ),
                        if (second != null)
                          Text(
                            second,
                            key: const Key('camera-note'),
                            textAlign: TextAlign.center,
                            style: AppType.second.copyWith(
                              color: _cameraNote != null
                                  ? AppColors.warningTextOnDark
                                  : AppColors.gray300,
                            ),
                          ),
                        if (!forCode && shots.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: _strip(),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                    child: Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: forCode
                                ? null
                                : _onDark(
                                    key: 'camera-pick',
                                    label: 'เลือกรูป',
                                    onPressed: full || _camera.shooting
                                        ? null
                                        : _pick,
                                  ),
                          ),
                        ),
                        _Shutter(
                          // The orange is on ต่อไป once there is a photo.
                          accent: shots.isEmpty || forCode,
                          busy: _camera.shooting,
                          onPressed: canShoot ? _shoot : null,
                        ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: forCode
                                ? _onDark(
                                    key: 'code-type',
                                    label: 'พิมพ์รหัสเอง',
                                    onPressed: _typeCode,
                                  )
                                : shots.isEmpty
                                ? _onDark(
                                    key: 'camera-type',
                                    label: 'พิมพ์เอง',
                                    onPressed: _openForm,
                                  )
                                : Container(
                                    margin: const EdgeInsets.only(left: 12),
                                    constraints: const BoxConstraints(
                                      maxWidth: 220,
                                    ),
                                    child: AppButton(
                                      key: const Key('camera-next'),
                                      label: 'ต่อไป (${shots.length})',
                                      big: true,
                                      fullWidth: true,
                                      onPressed: _camera.shooting
                                          ? null
                                          : _photosDone,
                                    ),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _typeCode() => _go(_Step.text, field: ProductField.partNo);

  Widget _onDark({
    required String key,
    required String label,
    required VoidCallback? onPressed,
  }) => TextButton(
    key: Key(key),
    style: TextButton.styleFrom(
      foregroundColor: AppColors.white,
      disabledForegroundColor: AppColors.gray500,
      minimumSize: const Size(64, 48),
    ),
    onPressed: onPressed,
    child: Text(label),
  );

  Widget _seenCode(Set<String> codes) => Container(
    key: const Key('seen-code'),
    margin: const EdgeInsets.all(12),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text.rich(
      TextSpan(
        children: [
          _tick(AppColors.forestGreen),
          TextSpan(
            text: ' รหัส  ',
            style: AppType.second.copyWith(color: AppColors.forestGreen),
          ),
          TextSpan(
            text: codes.join(' · '),
            style: AppType.partNo.copyWith(color: AppColors.navy),
          ),
        ],
      ),
    ),
  );

  /// An icon: the bundled fonts have no ✓.
  InlineSpan _tick(Color color) => WidgetSpan(
    alignment: PlaceholderAlignment.middle,
    child: Icon(Icons.check, size: 18, color: color),
  );

  Widget _cameraError(PhotoCameraError error) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        key: const Key('camera-error'),
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          const Icon(
            Icons.videocam_off_outlined,
            color: AppColors.gray300,
            size: 40,
          ),
          Text(
            _camera.errorText,
            textAlign: TextAlign.center,
            style: AppType.name.copyWith(color: AppColors.white),
          ),
          if (error == PhotoCameraError.denied)
            Text(
              'อนุญาตให้แอปหรือเบราว์เซอร์ใช้กล้อง แล้วกด ลองอีกครั้ง',
              textAlign: TextAlign.center,
              style: AppType.second.copyWith(color: AppColors.gray300),
            ),
          AppButton(
            key: const Key('camera-error-type'),
            label: _step == _Step.code ? 'พิมพ์รหัสเอง' : 'พิมพ์เอง',
            big: true,
            onPressed: _step == _Step.code ? _typeCode : _openForm,
          ),
          if (error != PhotoCameraError.noCamera)
            _onDark(
              key: 'camera-retry',
              label: 'ลองอีกครั้ง',
              onPressed: _camera.start,
            ),
        ],
      ),
    ),
  );

  Widget _stepPage() {
    final body = switch (_step) {
      _Step.price => _pad(
        key: 'price',
        title: 'ขายชิ้นละเท่าไร',
        money: true,
        initial: _draft.price,
        count: '1 จาก 2',
        note: 'รวม VAT แล้ว',
        quietLabel: 'ยังไม่รู้ราคา',
        onQuiet: () => _setNumber(() => _draft.price = 0),
        onDone: (v) => _setNumber(() => _draft.price = v.toDouble()),
      ),
      _Step.count => _pad(
        key: 'count',
        title: 'มีกี่ชิ้น',
        initial: _draft.stock,
        count: '2 จาก 2',
        onDone: (v) => _setNumber(() => _draft.stock = v.toInt()),
      ),
      _Step.cost => _pad(
        key: 'cost',
        title: 'ทุนชิ้นละเท่าไร',
        money: true,
        initial: _draft.cost == 0 ? null : _draft.cost,
        onDone: (v) => _setNumber(() => _draft.cost = v.toDouble()),
      ),
      _Step.text => _textStep(),
      _Step.category => _choices(
        title: 'เลือกประเภท',
        options: widget.categories,
        categories: true,
        onChosen: (v) => _setNumber(() => _draft[ProductField.category] = v),
      ),
      _Step.pickCode => _choices(
        title: 'เจอหลายรหัส เลือกอันที่ถูก',
        options: _part.codes.toList(),
        partNo: true,
        photo: true,
        onChosen: (v) => _setNumber(() => _part.picked = v),
        quietLabel: 'ไม่ใช่ทั้งหมด พิมพ์รหัสเอง',
        onQuiet: _typeCode,
      ),
      _Step.exists || _Step.addStock => _existsStep(),
      _ => _card(),
    };
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SafeArea(
        child: Column(
          children: [
            _topBar(
              dark: false,
              title: _step == _Step.card ? 'ดูอีกครั้ง' : 'เพิ่มสินค้า',
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: body,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _setNumber(VoidCallback set) {
    set();
    _next();
  }

  /// Wide: the box beside [main]; narrow: a small one above it.
  Widget _beside(Widget main, {double minHeight = 520}) => LayoutBuilder(
    builder: (context, c) {
      final wide = c.maxWidth >= _wide;
      final height = math.max(c.maxHeight, minHeight);
      final page = SizedBox(
        height: height,
        child: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 20,
                children: [
                  Expanded(child: _aboutBox(wide: true)),
                  SizedBox(width: math.min(480, c.maxWidth * 0.5), child: main),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  _aboutBox(wide: false),
                  Expanded(child: main),
                ],
              ),
      );
      return SingleChildScrollView(child: page);
    },
  );

  /// The box in the hand: its photo, its code, and the name when it arrives.
  Widget _aboutBox({required bool wide}) {
    final tones = AppTones.of(context);
    final code = _part.code;
    final name = _draft.shownName;
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (name.isNotEmpty)
          Text(
            name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppType.name,
          )
        else if (_part.reading)
          Text(
            _part.slow ? 'ช้ากว่าปกติ พิมพ์ชื่อเองได้' : 'กำลังอ่านชื่อจากรูป…',
            style: AppType.second.copyWith(color: tones.muted),
          ),
        if (code.isNotEmpty)
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: code, style: AppType.partNo),
                if (_part.codeFromBarcode) ...[
                  const TextSpan(text: '  '),
                  _tick(tones.success),
                  TextSpan(
                    text: ' จากบาร์โค้ด',
                    style: AppType.second.copyWith(color: tones.success),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
    final shot = _part.shots.firstOrNull;
    if (!wide) {
      return Row(
        spacing: 12,
        children: [
          if (shot != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.square(
                dimension: 84,
                child: _photo(shot.view, fit: BoxFit.cover),
              ),
            ),
          Expanded(child: words),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Expanded(
          child: shot == null
              ? const SizedBox.shrink()
              : ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: _photo(shot.view, fit: BoxFit.cover),
                ),
        ),
        SizedBox(
          height: 96,
          child: _Sheet(
            child: Align(alignment: Alignment.centerLeft, child: words),
          ),
        ),
      ],
    );
  }

  Widget _pad({
    required String key,
    required String title,
    required ValueChanged<num> onDone,
    num? initial,
    bool money = false,
    String? count,
    String? note,
    String? quietLabel,
    VoidCallback? onQuiet,
  }) => _beside(
    NumberPad(
      key: Key('pad-$key'),
      title: title,
      money: money,
      initial: initial,
      count: count,
      note: note,
      quietLabel: quietLabel,
      onQuiet: onQuiet,
      onDone: onDone,
      // A scanner gun, while the pad is open: that is this box's code.
      onScan: _part.code.isEmpty
          ? (code) => setState(() => _draft[ProductField.partNo] = code)
          : null,
    ),
  );

  Widget _textStep() {
    final forCode = _field == ProductField.partNo;
    return _TextStep(
      title: switch (_field) {
        ProductField.partNo =>
          _part.shots.isEmpty ? 'รหัสสินค้า' : 'พิมพ์รหัสที่เห็นบนกล่อง',
        ProductField.name => 'ชื่อภาษาอังกฤษ',
        ProductField.brand => 'ยี่ห้อ',
        ProductField.compat => 'ใช้กับรถรุ่น',
        _ => 'ชื่อสินค้า',
      },
      initial: forCode ? _part.code : _draft[_field],
      // A name and a code are needed; brand and car can be emptied.
      required: forCode || _field == ProductField.nameTH,
      // To read the number off.
      photo: forCode && _part.shots.isNotEmpty
          ? InteractiveViewer(maxScale: 6, child: _photo(_codePhoto.view))
          : null,
      onDone: (v) => _setNumber(() => _draft[_field] = v),
    );
  }

  /// The last photo: the label is what one adds.
  _Shot get _codePhoto => _part.shots.last;

  Widget _choices({
    required String title,
    required List<String> options,
    required ValueChanged<String> onChosen,
    bool categories = false,
    bool partNo = false,
    bool photo = false,
    String? quietLabel,
    VoidCallback? onQuiet,
  }) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: ListView(
        children: [
          Text(title, style: _titleStyle),
          const SizedBox(height: 12),
          if (photo && _part.shots.isNotEmpty) ...[
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.4,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: _photo(_codePhoto.view),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final o in options)
                Material(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(10),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => onChosen(o),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 60),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                      child: DefaultTextStyle.merge(
                        style: partNo ? _bigCode : AppType.name,
                        child: categories ? CategoryLabel(o, options) : Text(o),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (quietLabel != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('choices-quiet'),
                onPressed: onQuiet,
                child: Text(quietLabel),
              ),
            ),
        ],
      ),
    ),
  );

  static const _titleStyle = TextStyle(
    fontSize: 26,
    height: 1.35,
    fontWeight: FontWeight.w700,
  );
  static final _bigCode = AppType.partNo.copyWith(fontSize: 24);

  Widget _existsStep() {
    final product = _existing;
    if (product == null) return const SizedBox.shrink();
    if (_step == _Step.addStock) {
      final sent = switch (_part.stockSent) {
        (final id, final pieces) when id == product.id => pieces,
        _ => null,
      };
      return _beside(
        NumberPad(
          title: 'รับเพิ่มกี่ชิ้น',
          initial: sent,
          note: 'ตอนนี้มี ${product.stock} ชิ้น',
          doneLabel: _saveError == null ? 'เพิ่มสต็อก' : 'ลองอีกครั้ง',
          busy: _busy,
          locked: sent != null,
          error: _saveError,
          onDone: (v) => _addStock(product, v.toInt()),
        ),
      );
    }
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: _Sheet(
            child: Column(
              key: const Key('product-exists'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 14,
              children: [
                const Text('มีสินค้านี้แล้ว', style: _titleStyle),
                Row(
                  spacing: 14,
                  children: [
                    SizedBox(
                      height: MediaQuery.textScalerOf(context).scale(70),
                      child: StockBlock(product),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            product.nameTH.isEmpty
                                ? product.name
                                : product.nameTH,
                            style: AppType.name,
                          ),
                          Text(product.partNo, style: AppType.partNo),
                          Text(
                            baht(product.price),
                            style: AppType.second.copyWith(
                              color: AppTones.of(context).muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_saveError case final error?)
                  Text(
                    error,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                AppButton(
                  key: const Key('exists-add-stock'),
                  label: 'เพิ่มสต็อก',
                  big: true,
                  onPressed: () => _go(_Step.addStock),
                ),
                Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: AppButton.secondary(
                        key: const Key('exists-edit'),
                        label: 'แก้ไขสินค้านี้',
                        onPressed: () => _openExisting(product),
                      ),
                    ),
                    Expanded(
                      child: AppButton.secondary(
                        key: const Key('exists-other'),
                        label: 'ไม่ใช่ตัวนี้',
                        onPressed: _typeCode,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── The card ──────────────────────────────────────────────────────────────

  Widget _card() {
    final tones = AppTones.of(context);
    final part = _part;
    final d = _draft;
    final name = d.shownName;
    final english = d[ProductField.name];
    final canAdd = part.shots.length < _maxShots && _aiOn == true;
    void edit(ProductField field) => _go(_Step.text, field: field);

    final facts = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          key: const Key('card-name'),
          onTap: _busy ? null : () => edit(ProductField.nameTH),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Align(
              alignment: Alignment.centerLeft,
              child: name.isEmpty
                  ? _Yellow(
                      part.reading ? 'กำลังอ่านชื่อจากรูป…' : 'ยังไม่มีชื่อ',
                    )
                  : Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 4,
                      children: [
                        Text(name, style: _titleStyle),
                        if (d.isUnsure(
                          d[ProductField.nameTH].isEmpty
                              ? ProductField.name
                              : ProductField.nameTH,
                        ))
                          const _Yellow('ดูอีกที'),
                      ],
                    ),
            ),
          ),
        ),
        if (english.isNotEmpty && english != name)
          _line(
            'อังกฤษ',
            () => edit(ProductField.name),
            key: 'card-name-en',
            text: english,
            unsure: d.isUnsure(ProductField.name),
          ),
        _line(
          'ยี่ห้อ',
          () => edit(ProductField.brand),
          key: 'card-brand',
          text: d[ProductField.brand],
          unsure: d.isUnsure(ProductField.brand),
        ),
        _line(
          'ประเภท',
          () => _go(_Step.category),
          key: 'card-category',
          text: d[ProductField.category],
          category: true,
          unsure: d.isUnsure(ProductField.category),
          missing: 'ยังไม่เลือก',
        ),
        if (d[ProductField.compat].isNotEmpty)
          _line(
            'รถ',
            () => edit(ProductField.compat),
            key: 'card-car',
            text: d[ProductField.compat],
            unsure: d.isUnsure(ProductField.compat),
          ),
        _line(
          'รหัส',
          _typeCode,
          key: 'card-code',
          text: part.code,
          style: _bigCode,
          missing: 'ยังไม่มี',
        ),
        _line(
          'ราคาขาย',
          () => _go(_Step.price),
          key: 'card-price',
          text: d.price == 0 ? '' : baht(d.price ?? 0),
          missing: 'ยังไม่รู้ราคา',
        ),
        _line(
          'จำนวน',
          () => _go(_Step.count),
          key: 'card-count',
          text: '${d.stock ?? 0} ชิ้น',
        ),
        _line(
          'ทุน',
          () => _go(_Step.cost),
          key: 'card-cost',
          text: d.cost == 0 ? '' : baht(d.cost),
          missing: 'ยังไม่ใส่',
          last: true,
        ),
      ],
    );

    // What the photos gave, and the way back to the camera: another side of
    // the box comes before typing.
    final unsure = ProductField.values.any(
      // The car is always one to check; it alone is no reason for a photo.
      (f) => f != ProductField.compat && d.isUnsure(f),
    );
    final missing = name.isEmpty || d[ProductField.category].isEmpty;
    final note = switch (null) {
      _ when _aiOn != true || part.shots.isEmpty => null,
      _ when part.reading =>
        part.slow ? 'ช้ากว่าปกติ พิมพ์ชื่อเองได้' : 'AI กำลังอ่านรูป…',
      _ when part.aiError != null => part.aiError,
      _ when part.nothingRead => 'อ่านรูปไม่ออก',
      _ when canAdd && (missing || unsure) =>
        'ยังไม่แน่ใจบางอย่าง ถ่ายอีกด้านแล้ว AI อ่านให้ใหม่',
      _ => null,
    };
    // Nothing came out of these photos: another side first, typing beside it.
    final photoFirst =
        canAdd &&
        name.isEmpty &&
        part.shots.isNotEmpty &&
        !part.reading &&
        part.aiError == null;
    final photos = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (part.shots.isNotEmpty) _strip(),
        if (note != null)
          Row(
            key: const Key('card-ai-note'),
            spacing: 10,
            children: [
              if (part.reading)
                const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              Expanded(child: Text(note, style: AppType.second)),
              if (part.aiError != null)
                TextButton(
                  key: const Key('card-ai-retry'),
                  onPressed: _busy ? null : () => _ask(again: true),
                  child: const Text('ลองอีกครั้ง'),
                ),
            ],
          ),
        if ((canAdd || part.shots.isEmpty) && !photoFirst)
          AppButton.secondary(
            key: const Key('card-more-photos'),
            label: part.shots.isEmpty ? 'ถ่ายรูป' : 'ถ่ายเพิ่ม',
            icon: Icons.photo_camera_outlined,
            onPressed: _busy ? null : () => _go(_Step.camera),
          ),
      ],
    );

    final (label, action) = switch (null) {
      _ when part.code.isEmpty => ('ใส่รหัส', _next),
      _ when photoFirst => ('ถ่ายเพิ่ม', () => _go(_Step.camera)),
      _ when name.isEmpty => ('พิมพ์ชื่อ', () => edit(ProductField.nameTH)),
      _ when d[ProductField.category].isEmpty => (
        'เลือกประเภท',
        () => _go(_Step.category),
      ),
      _ => ('บันทึก', _save),
    };

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _Sheet(
                padding: 0,
                child: LayoutBuilder(
                  builder: (context, c) {
                    final wide = c.maxWidth >= _wide;
                    final main = part.shots.isEmpty
                        ? null
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: _photo(
                              part.shots.first.view,
                              fit: BoxFit.cover,
                            ),
                          );
                    final left = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 12,
                      children: [
                        if (main != null)
                          SizedBox(
                            height: wide
                                ? math.max(160, c.maxHeight - 240)
                                : 150,
                            child: main,
                          ),
                        photos,
                      ],
                    );
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 24,
                              children: [
                                Expanded(child: left),
                                Expanded(child: facts),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 8,
                              children: [left, facts],
                            ),
                    );
                  },
                ),
              ),
            ),
            if (_saveError case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  error,
                  key: const Key('card-error'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: tones.danger,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            AppButton(
              key: const Key('card-main'),
              label: label,
              big: true,
              busy: _busy,
              onPressed: action,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (photoFirst)
                  Flexible(
                    child: TextButton(
                      key: const Key('card-type-name'),
                      onPressed: () => edit(ProductField.nameTH),
                      child: const Text('พิมพ์ชื่อเอง'),
                    ),
                  ),
                Flexible(
                  child: TextButton(
                    key: const Key('card-more'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 48),
                    ),
                    onPressed: _busy ? null : _openForm,
                    child: const Text('รายละเอียดเพิ่มเติม'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _line(
    String label,
    VoidCallback onTap, {
    required String key,
    required String text,
    String? missing,
    bool category = false,
    bool unsure = false,
    bool last = false,
    TextStyle style = AppType.amount,
  }) {
    final tones = AppTones.of(context);
    return InkWell(
      key: Key(key),
      onTap: _busy ? null : onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(vertical: 6),
        decoration: last
            ? null
            : BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: Theme.of(context).dividerColor),
                ),
              ),
        child: Row(
          spacing: 12,
          children: [
            Text(label, style: AppType.second.copyWith(color: tones.muted)),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 2,
                children: [
                  if (text.isNotEmpty && category)
                    DefaultTextStyle.merge(
                      style: style,
                      child: CategoryLabel(text, widget.categories),
                    )
                  else if (text.isNotEmpty)
                    Text(text, textAlign: TextAlign.end, style: style)
                  else if (missing != null)
                    _Yellow(missing)
                  else
                    Text('–', style: style.copyWith(color: tones.muted)),
                  if (unsure) const _Yellow('ดูอีกที'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A white sheet.
class _Sheet extends StatelessWidget {
  const _Sheet({required this.child, this.padding = 16});

  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    borderRadius: BorderRadius.circular(10),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: EdgeInsets.all(padding), child: child),
  );
}

/// Something to look at once more.
class _Yellow extends StatelessWidget {
  const _Yellow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    decoration: BoxDecoration(
      color: AppColors.low,
      borderRadius: BorderRadius.circular(7),
    ),
    child: Text(
      text,
      style: AppType.second.copyWith(
        color: AppColors.onLow,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _Shutter extends StatelessWidget {
  const _Shutter({
    required this.accent,
    required this.busy,
    required this.onPressed,
  });

  final bool accent;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'ถ่าย',
    child: InkResponse(
      key: const Key('camera-shutter'),
      onTap: onPressed,
      radius: 42,
      child: Container(
        width: 80,
        height: 80,
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            width: 4,
            color: onPressed == null ? AppColors.gray500 : AppColors.white,
          ),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: onPressed == null
                ? AppColors.gray600
                : accent
                ? AppColors.action
                : AppColors.white,
          ),
          child: busy
              ? const Padding(
                  padding: EdgeInsets.all(18),
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: AppColors.white,
                  ),
                )
              : null,
        ),
      ),
    ),
  );
}

/// One line of text asked on its own page.
class _TextStep extends StatefulWidget {
  const _TextStep({
    required this.title,
    required this.initial,
    required this.required,
    required this.onDone,
    this.photo,
  });

  final String title;
  final String initial;
  final bool required;
  final Widget? photo;
  final ValueChanged<String> onDone;

  @override
  State<_TextStep> createState() => _TextStepState();
}

class _TextStepState extends State<_TextStep> {
  late final _text = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.length,
    )
    ..addListener(() => setState(() {}));

  bool get _ok => !widget.required || _text.text.trim().isNotEmpty;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    if (_ok) widget.onDone(_text.text);
  }

  @override
  Widget build(BuildContext context) => Padding(
    // Above the on-screen keyboard: this page has no Scaffold.
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.photo case final photo?)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: photo,
                  ),
                ),
              ),
            Flexible(
              flex: 0,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    Text(widget.title, style: _AddByPhotoPageState._titleStyle),
                    TextField(
                      key: const Key('step-text'),
                      controller: _text,
                      autofocus: true,
                      style: const TextStyle(fontSize: 22, height: 1.4),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _done(),
                    ),
                    AppButton(
                      key: const Key('step-text-done'),
                      label: 'ต่อไป',
                      big: true,
                      onPressed: _ok ? _done : null,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
