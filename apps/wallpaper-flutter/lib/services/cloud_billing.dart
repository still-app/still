class CloudBillingStatus {
  const CloudBillingStatus({
    required this.available,
    required this.canManage,
    required this.hasActiveSubscription,
    this.checkoutPending = false,
    this.lifetime = false,
  });

  factory CloudBillingStatus.fromJson(Map<String, Object?> json) =>
      CloudBillingStatus(
        available: json['available'] == true,
        canManage: json['canManage'] == true,
        hasActiveSubscription: json['hasActiveSubscription'] == true,
        checkoutPending: json['checkoutPending'] == true,
        lifetime: json['lifetime'] == true,
      );

  final bool available;
  final bool canManage;
  final bool hasActiveSubscription;
  final bool checkoutPending;
  final bool lifetime;
}

abstract interface class CloudBilling {
  Future<CloudBillingStatus> billingStatus();
  Future<void> openCheckout();
  Future<void> openBillingPortal();
  Future<void> refreshAccount();
}
