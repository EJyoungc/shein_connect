import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shein_pro/models/cart_item_model.dart';
import 'package:shein_pro/models/procurement_session_model.dart';
import 'package:shein_pro/models/session_order_model.dart';
import 'package:shein_pro/services/cart_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Order workflow guards', () {
    test('canRemove is true only for OPEN sessions with PENDING_PAYMENT or REJECTED status', () {
      const openPending = SessionOrderModel(
        id: 'o1',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.pendingPayment,
        sessionStatus: SessionStatus.open,
      );
      const openRejected = SessionOrderModel(
        id: 'o2',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.rejected,
        sessionStatus: SessionStatus.open,
      );
      const openVerifying = SessionOrderModel(
        id: 'o3',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.verifying,
        sessionStatus: SessionStatus.open,
      );
      const openPaid = SessionOrderModel(
        id: 'o4',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.paid,
        sessionStatus: SessionStatus.open,
      );
      const lockedPending = SessionOrderModel(
        id: 'o5',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.pendingPayment,
        sessionStatus: SessionStatus.locked,
      );

      expect(openPending.canRemove, isTrue);
      expect(openRejected.canRemove, isTrue);
      expect(openVerifying.canRemove, isFalse);
      expect(openPaid.canRemove, isFalse);
      expect(lockedPending.canRemove, isFalse);
    });

    test('canModifyProof blocks PAID orders and allows REJECTED even if batch locked', () {
      const paidOrder = SessionOrderModel(
        id: 'o1',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.paid,
        sessionStatus: SessionStatus.open,
      );
      const lockedRejected = SessionOrderModel(
        id: 'o2',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.rejected,
        sessionStatus: SessionStatus.locked,
      );
      const lockedPending = SessionOrderModel(
        id: 'o3',
        sessionId: 's1',
        userId: 'u1',
        totalCostLocal: 17500,
        paymentStatus: PaymentStatus.pendingPayment,
        sessionStatus: SessionStatus.locked,
      );

      expect(paidOrder.canModifyProof, isFalse);
      expect(lockedRejected.canModifyProof, isTrue);
      expect(lockedPending.canModifyProof, isFalse);
    });
  });

  group('CartService dynamic exchange rate & DB serialization', () {
    test('getSubtotalMwk uses provided session exchange rate', () async {
      final cart = CartService();
      await cart.addItem(
        CartItem(
          id: 'item_1',
          url: 'https://m.shein.com/p-1.html',
          name: 'Test Dress',
          price: '\$10.00',
          numericPrice: 10.0,
          quantity: 2,
        ),
      );

      expect(cart.subtotalUsd, 20.0);
      expect(cart.getSubtotalMwk(2000.0), 40000.0);
    });

    test('CartItem.fromDb preserves quantity and notes', () {
      final item = CartItem.fromDb({
        'id': '00000000-0000-0000-0000-000000000001',
        'product_name': 'Dress',
        'product_url': 'https://m.shein.com/dress.html',
        'image_url': 'https://img.ltwebstatic.com/a.jpg',
        'price_usd': 12.5,
        'selected_option': 'Size: M',
        'quantity': 3,
        'notes': 'Blue preferred',
      });

      expect(item.quantity, 3);
      expect(item.notes, 'Blue preferred');
      expect(item.totalPrice, 37.5);
    });
  });
}
