import 'package:dio/dio.dart';
import 'package:fpdart/fpdart.dart';

import '../../../../core/errors/failures.dart';
import '../../../../services/crypto/pq_hybrid.dart';
import '../../../../services/crypto/signed_transfer.dart';
import '../../data/models/tagged_key_status.dart';
import '../../data/models/transfer_fee.dart';
import '../../data/models/wallet_model.dart';
import '../../data/models/transaction_page.dart';

abstract class WalletRepository {
  Future<Either<Failure, WalletModel>> getWallet(String address);

  Future<Either<Failure, TransactionPage>> getTransactions(
    String address, {
    int offset = 0,
    int limit = 20,
    String? creditAfter,
    CancelToken? cancelToken,
  });

  Future<Either<Failure, Map<String, dynamic>>> sendTransaction({
    required String from,
    required String to,
    required String amountBaseUnits,
    required Ed25519TransferSigner signer,

    /// Runs with the signed nonce, right before the post.
    Future<void> Function(String nonce)? onBeforeSubmit,
    TransferFeeQuote? reviewedFee,
  });

  /// Reads an account's post-quantum hybrid key status (`pq_hybrid_sig_v1`).
  Future<Either<Failure, TaggedKeyStatus>> getTaggedKeyStatus(String address);

  /// Submits a dual-authorized `TaggedKeyUpgrade` upgrading a classical
  /// Ed25519 account to [account]'s hybrid PQ key.
  Future<Either<Failure, Map<String, dynamic>>> submitTaggedKeyUpgrade({
    required String address,
    required HybridPqAccount account,
    required bool stationOwnerAcknowledged,
    required bool allowlistAcknowledged,
    required bool nodeBondAcknowledged,
  });

  /// Signs and submits a hybrid PQ (`tagged_key_auth`) transparent transfer
  /// for an upgraded or native `addr_v2` post-quantum wallet.
  Future<Either<Failure, Map<String, dynamic>>> sendHybridPqTransaction({
    required String from,
    required String to,
    required String amountBaseUnits,
    required HybridPqAccount account,

    /// Runs with the signed nonce, right before the post.
    Future<void> Function(String nonce)? onBeforeSubmit,
    TransferFeeQuote? reviewedFee,
  });

  /// The account's nonce as committed on chain.
  Future<Either<Failure, String>> getAccountNonce(String address);

  /// The block holding [hash] in the wallet's chain history, or null if it
  /// isn't there.
  Future<Either<Failure, int?>> findIncludedBlock(String address, String hash);

  Future<Either<Failure, String>> generateStealthAddress(
    String recipientAddress,
  );

  Future<Either<Failure, Map<String, dynamic>>> sendPrivateTransaction({
    required String from,
    required String to,
    required String amount,
    required String privacyLevel,
    String? memo,
  });

  Future<Either<Failure, TransferFeeQuote>> getTransferFee(String address);

  Future<Either<Failure, Map<String, dynamic>>> sponsorGas({
    required String walletAddress,
    required Map<String, dynamic> userOp,
  });

  Future<Either<Failure, Map<String, dynamic>>> submitUserOp({
    required Map<String, dynamic> userOp,
  });
}
