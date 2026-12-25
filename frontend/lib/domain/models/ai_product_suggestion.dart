/// What the shop's AI read off a product photo — the `data` of
/// `POST /ai/product-suggestions` (02_API_SCREENS.md §3.2.1). A proposal for
/// the Add-product form, never saved by itself. It carries no part number or
/// barcode: those come from a scan or from typing only.
class AiProductSuggestion {
  final String? name;
  final String? nameTH;
  final String? brand;
  final String? category;

  /// The wire names of the fields a person must check; every null field is one.
  final Set<String> unsure;

  const AiProductSuggestion({
    this.name,
    this.nameTH,
    this.brand,
    this.category,
    this.unsure = const {},
  });

  /// Nothing could be read off the photo.
  bool get isEmpty =>
      name == null && nameTH == null && brand == null && category == null;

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
      unsure: unsure,
    );
  }
}
