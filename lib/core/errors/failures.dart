sealed class Failure {
  final String message;
  final int? statusCode;
  final String? code;

  const Failure(this.message, {this.statusCode, this.code});
}

class ServerFailure extends Failure {
  const ServerFailure(super.message, {super.statusCode, super.code});
}

/// A structured 409/422 refusal returned specifically by the upgrade POST.
/// Never constructed from preflight GETs, timeouts, lost replies, or prose.
class PqUpgradeRefusalFailure extends Failure {
  const PqUpgradeRefusalFailure({
    required String code,
    required int statusCode,
    required String message,
  }) : super(message, statusCode: statusCode, code: code);
}

class NotAvailableFailure extends Failure {
  final String? detail;

  const NotAvailableFailure(super.message, {this.detail, int statusCode = 501})
    : super(statusCode: statusCode);
}

class NetworkFailure extends Failure {
  const NetworkFailure([super.message = 'No internet connection']);
}

class CacheFailure extends Failure {
  const CacheFailure([super.message = 'Cache error']);
}

class AuthFailure extends Failure {
  const AuthFailure([super.message = 'Authentication failed']);
}

class ValidationFailure extends Failure {
  const ValidationFailure(super.message);
}

class SecurityFailure extends Failure {
  const SecurityFailure([super.message = 'Secure connection failed']);
}
