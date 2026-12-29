import 'package:drift/drift.dart' show Value;

import '../../data/db/database.dart';
import 'ai_product_suggestion.dart';

/// The text fields of a product, as a person or the AI fills them.
enum ProductField { partNo, name, nameTH, brand, category, compat }

/// A product being added, shared by the photo flow and the form. It knows who
/// filled a field: the AI never changes one a person has filled.
class ProductDraft {
  final _text = <ProductField, String>{};
  final _byPerson = <ProductField>{};

  /// What the AI was unsure of and nobody has looked at since.
  final _unsure = <ProductField>{};

  /// Null = not asked yet. 0 = not known (บันทึก asks once more).
  double? price;
  int? stock;
  double cost = 0;
  int minStock = 1;

  String operator [](ProductField field) => _text[field] ?? '';

  /// A person's value (typed, scanned, chosen, or one they looked at).
  void operator []=(ProductField field, String value) {
    _text[field] = value.trim();
    _byPerson.add(field);
    _unsure.remove(field);
  }

  bool fromAi(ProductField field) =>
      this[field].isNotEmpty && !_byPerson.contains(field);
  bool isUnsure(ProductField field) =>
      _unsure.contains(field) && this[field].isNotEmpty;

  /// A person has put something in.
  bool get touched => _byPerson.isNotEmpty || price != null || stock != null;

  /// The shown name: Thai first, as in the list.
  String get shownName => this[ProductField.nameTH].isNotEmpty
      ? this[ProductField.nameTH]
      : this[ProductField.name];

  /// Everything the AI filled goes, everything a person filled stays.
  void clearAi() {
    _text.removeWhere((field, _) => !_byPerson.contains(field));
    _unsure.clear();
  }

  /// Puts an answer in the place of the AI's earlier one. A category the shop
  /// does not have ([categories]) is left out.
  void applyAi(AiProductSuggestion answer, List<String> categories) {
    clearAi();
    final values = {
      ProductField.name: answer.name,
      ProductField.nameTH: answer.nameTH,
      ProductField.brand: answer.brand,
      ProductField.category: categories.contains(answer.category)
          ? answer.category
          : null,
      ProductField.compat: answer.compat,
    };
    for (final MapEntry(key: field, :value) in values.entries) {
      if (value == null || _byPerson.contains(field)) continue;
      _text[field] = value;
      if (answer.unsure.contains(field.name)) _unsure.add(field);
    }
  }

  /// Either name is enough. `products.name` is NOT NULL and the server refuses
  /// a blank one, so a Thai-only product stores the Thai name in both.
  ProductsCompanion toCompanion() {
    final compat = this[ProductField.compat];
    final name = this[ProductField.name];
    return ProductsCompanion.insert(
      id: '', // repo's add() overrides this with newUuid()
      partNo: this[ProductField.partNo],
      name: name.isNotEmpty ? name : this[ProductField.nameTH],
      nameTH: this[ProductField.nameTH],
      category: this[ProductField.category],
      brand: this[ProductField.brand],
      price: price ?? 0,
      cost: cost,
      stock: stock ?? 0,
      minStock: minStock,
      compat: Value(compat.isEmpty ? null : compat),
    );
  }
}
