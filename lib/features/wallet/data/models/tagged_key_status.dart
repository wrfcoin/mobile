import '../../../../services/crypto/pq_hybrid.dart';

/// Account post-quantum hybrid key status read from
/// `GET /api/wallet/:address/tagged-key` (`core4` `pq_hybrid_sig_v1`, Stage 2D).
class TaggedKeyStatus {
  const TaggedKeyStatus({
    required this.address,
    required this.nextHeight,
    required this.featureActiveAtNextHeight,
    required this.nextNonce,
    required this.generation,
    required this.upgraded,
    this.suiteTag,
    this.suiteName,
    this.keyId,
    required this.classicalDisabled,
  });

  final String address;
  final int nextHeight;
  final bool featureActiveAtNextHeight;
  final int nextNonce;
  final int generation;
  final bool upgraded;
  final int? suiteTag;
  final String? suiteName;
  final String? keyId;
  final bool classicalDisabled;

  /// Active [HybridPqSuite] when [upgraded] is true, or `null` for classical accounts.
  HybridPqSuite? get activeSuite {
    if (!upgraded && !classicalDisabled) return null;
    return switch (suiteTag) {
      CryptoSuiteId.hybridEd25519MlDsa65 => HybridPqSuite.hybridEd25519MlDsa65,
      CryptoSuiteId.hybridEd25519MlDsa87 => HybridPqSuite.hybridEd25519MlDsa87,
      _ => null,
    };
  }

  factory TaggedKeyStatus.fromJson(Map<String, dynamic> json) {
    final active = json['feature_active_at_next_height'];
    final upgraded = json['upgraded'];
    final nextHeight = json['next_height'];
    final nextNonce = json['next_nonce'];
    if (active is! bool ||
        upgraded is! bool ||
        json['classical_disabled'] is! bool ||
        nextHeight is! int ||
        nextNonce is! int) {
      throw const FormatException('Unexpected tagged-key status response');
    }
    return TaggedKeyStatus(
      address: (json['address'] ?? '').toString(),
      nextHeight: nextHeight,
      featureActiveAtNextHeight: active,
      nextNonce: nextNonce,
      generation: json['generation'] is int ? json['generation'] as int : 0,
      upgraded: upgraded,
      suiteTag: json['suite_tag'] is int ? json['suite_tag'] as int : null,
      suiteName: json['suite_name'] is String
          ? json['suite_name'] as String
          : null,
      keyId: json['key_id'] is String ? json['key_id'] as String : null,
      classicalDisabled: json['classical_disabled'] == true,
    );
  }
}
