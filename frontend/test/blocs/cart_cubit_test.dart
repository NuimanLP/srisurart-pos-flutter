import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';

const _pad = ProductRow(
  id: 'p1', partNo: 'P-1', name: 'pad', nameTH: 'ผ้าเบรก', category: 'c',
  brand: '', price: 100, cost: 60, stock: 5, minStock: 0,
);

void main() {
  // `unclear` keeps these very lines from being sold a second time. On other
  // lines it would stop a bill that was never sent.
  test('a changed bill is no longer the one that was sent', () {
    final cart = CartCubit();
    addTearDown(cart.close);
    cart
      ..add(_pad)
      ..unclear = const UnclearSale('sale-1', null);
    expect(cart.sentAs, 'sale-1');
    cart.add(_pad);
    expect(cart.state.single.qty, 2);
    expect(cart.sentAs, isNull);
  });
}
