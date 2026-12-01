class PlatformDriverException implements Exception {
  const PlatformDriverException(this.message);

  final String message;

  @override
  String toString() => message;
}

class PlatformDriverAuthorizationRequired extends PlatformDriverException {
  const PlatformDriverAuthorizationRequired(this.driverId, this.fingerprint)
    : super('Platform driver authorization is required');

  final String driverId;
  final String fingerprint;
}
