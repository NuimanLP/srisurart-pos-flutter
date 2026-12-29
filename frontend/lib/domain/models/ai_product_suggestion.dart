/// What the shop's AI read off one product's photos — the `data` of
/// `POST /ai/product-suggestions` (02_API_SCREENS.md §3.2.1). A proposal for
/// the Add-product form, never saved by itself. It carries no part number or
/// barcode: those come from a scan or from typing only.
class AiProductSuggestion {
  final String? name;
  final String? nameTH;
  final String? brand;
  final String? category;

  /// The car, only as printed on the box; always one to check. Null from a
  /// server that does not read it.
  final String? compat;

  /// The wire names of the fields a person must check; every null field is one.
  final Set<String> unsure;

  const AiProductSuggestion({
    this.name,
    this.nameTH,
    this.brand,
    this.category,
    this.compat,
    this.unsure = const {},
  });

  /// Nothing could be read off the photos.
  bool get isEmpty =>
      name == null &&
      nameTH == null &&
      brand == null &&
      category == null &&
      compat == null;

  factory AiProductSuggestion.fromJson(Map<String, dynamic> json) {
    final unsure = {...?(json['unsure'] as List?)?.whereType<String>()};
    String? read(String key) {
      final v = (json[key] as String?)?.trim() ?? '';
      if (v.isNotEmpty) return v;
      unsure.add(key);
      return null;
    }

    return AiProductSuggestion(
      name: read('name'),
      nameTH: read('nameTH'),
      brand: read('brand'),
      category: read('category'),
      compat: read('compat'),
      unsure: unsure,
    );
  }
}
