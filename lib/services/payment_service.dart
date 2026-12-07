import 'package:logger/logger.dart';

/// Placeholder kept so app start-up and the provider tree stay the same.
///
/// Real checkout goes through [StripePaymentService] and the
/// create-checkout-session server function. Plan names and prices live in
/// plan_model.dart only.
class PaymentService {
  static final PaymentService _instance = PaymentService._internal();

  factory PaymentService() {
    return _instance;
  }

  PaymentService._internal();

  final Logger _logger = Logger();

  /// Records whether a publishable key is configured. The key itself is
  /// never logged.
  void initialize(String publishableKey) {
    _logger.i(
      publishableKey.trim().isEmpty
          ? 'Payment service started without a publishable key.'
          : 'Payment service started.',
    );
  }
}
