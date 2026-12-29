import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fpdart/fpdart.dart';

import '../../../../core/errors/dio_error_mapper.dart';
import '../../../../core/errors/failures.dart';
import '../../domain/pq_upgrade_notice.dart';
import '../../domain/repositories/wallet_repository.dart';
import '../../../../services/crypto/pq_hybrid.dart';
import '../../../../services/crypto/signed_transfer.dart';
import '../datasources/wallet_remote_datasource.dart';
import '../models/tagged_key_status.dart';
import '../models/transfer_fee.dart';
import '../models/wallet_model.dart';
import '../models/transaction_page.dart';

const pendingTransferMessage =
    'Previous transfer still pending. Check wallet history. Do not resend.';

final walletRepositoryProvider = Provider<WalletRepository>((ref) {
  return WalletRepositoryImpl(ref.watch(walletRemoteDataSourceProvider));
});

class WalletRepositoryImpl implements WalletRepository {
  final WalletRemoteDataSource _dataSource;

  WalletRepositoryImpl(this._dataSource);

  @override
  Future<Either<Failure, WalletModel>> getWallet(String address) async {
    try {
      final wallet = await _dataSource.getWallet(address);
      return Right(wallet);
    } on StateError catch (e) {
      return Left(ServerFailure(e.message));
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, TransactionPage>> getTransactions(
    String address, {
    int offset = 0,
    int limit = 20,
    String? creditAfter,
    CancelToken? cancelToken,
  }) async {
    try {
      final transactions = await _dataSource.getTransactions(
        address,
        offset: offset,
        limit: limit,
        creditAfter: creditAfter,
        cancelToken: cancelToken,
      );
      return Right(transactions);
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Map<String, dynamic>>> sendTransaction({
    required String from,
    required String to,
    required String amountBaseUnits,
    required Ed25519TransferSigner signer,
    Future<void> Function(String nonce)? onBeforeSubmit,
    TransferFeeQuote? reviewedFee,
  }) async {
    try {
      final result = await _dataSource.sendTransaction(
        from: from,
        to: to,
        amountBaseUnits: amountBaseUnits,
        signer: signer,
        onBeforeSubmit: onBeforeSubmit,
        reviewedFee: reviewedFee,
      );
      return Right(result);
    } on DioException catch (e) {
      // A send using the still-current account nonce conflicts while the
      // previous transfer awaits inclusion. Leave the next attempt to the user.
      if (e.response?.statusCode == 409) {
        return const Left(
          ServerFailure(pendingTransferMessage, statusCode: 409),
        );
      }
      return Left(DioErrorMapper.map(e));
    } on ArgumentError catch (e) {
      return Left(ValidationFailure(e.message.toString()));
    } on StateError catch (e) {
      return Left(ServerFailure(e.message));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, TaggedKeyStatus>> getTaggedKeyStatus(
    String address,
  ) async {
    try {
      final status = await _dataSource.getTaggedKeyStatus(address);
      return Right(status);
    } on ArgumentError catch (e) {
      return Left(ValidationFailure(e.message.toString()));
    } on FormatException catch (e) {
      return Left(ServerFailure(e.message));
    } on StateError catch (e) {
      return Left(ServerFailure(e.message));
    } on DioException catch (e) {
      // Classify here, before the general mapper discards timeouts and
      // status codes. Decoding, cancellation and TLS failures stay distinct.
      final code = e.response?.statusCode;
      if (code == 503) {
        // A missing Reader is a configuration error. The PQ status provider
        // must show it immediately instead of retrying the same request.
        final failure = DioErrorMapper.map(e);
        if (failure is NotAvailableFailure) return Left(failure);
      }
      if (e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.transformTimeout ||
          (e.type == DioExceptionType.badResponse &&
              code != null &&
              code >= 500 &&
              code < 600 &&
              code != 501)) {
        return const Left(NetworkFailure('Could not read the signing mode.'));
      }
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Map<String, dynamic>>> submitTaggedKeyUpgrade({
    required String address,
    required HybridPqAccount account,
    required bool stationOwnerAcknowledged,
    required bool allowlistAcknowledged,
    required bool nodeBondAcknowledged,
  }) async {
    try {
      final result = await _dataSource.submitTaggedKeyUpgrade(
        address: address,
        account: account,
        stationOwnerAcknowledged: stationOwnerAcknowledged,
        allowlistAcknowledged: allowlistAcknowledged,
        nodeBondAcknowledged: nodeBondAcknowledged,
      );
      return Right(result);
    } on TaggedKeyUpgradePostRefusedException catch (e) {
      return Left(
        PqUpgradeRefusalFailure(
          code: e.code,
          statusCode: e.statusCode,
          message: mapPqUpgradeRefusalCode(e.code),
        ),
      );
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } on ArgumentError catch (e) {
      return Left(ValidationFailure(e.message.toString()));
    } on StateError catch (e) {
      return Left(ServerFailure(e.message));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Map<String, dynamic>>> sendHybridPqTransaction({
    required String from,
    required String to,
    required String amountBaseUnits,
    required HybridPqAccount account,
    Future<void> Function(String nonce)? onBeforeSubmit,
    TransferFeeQuote? reviewedFee,
  }) async {
    try {
      final result = await _dataSource.sendHybridPqTransaction(
        from: from,
        to: to,
        amountBaseUnits: amountBaseUnits,
        account: account,
        onBeforeSubmit: onBeforeSubmit,
        reviewedFee: reviewedFee,
      );
      return Right(result);
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) {
        return const Left(
          ServerFailure(pendingTransferMessage, statusCode: 409),
        );
      }
      return Left(DioErrorMapper.map(e));
    } on ArgumentError catch (e) {
      return Left(ValidationFailure(e.message.toString()));
    } on StateError catch (e) {
      return Left(ServerFailure(e.message));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, String>> getAccountNonce(String address) async {
    try {
      // The edge admits only a lowercase address here.
      return Right(
        await _dataSource.getAccountNonce(address.trim().toLowerCase()),
      );
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, int?>> findIncludedBlock(
    String address,
    String hash,
  ) async {
    try {
      return Right(await _dataSource.findIncludedBlock(address, hash));
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, String>> generateStealthAddress(
    String recipientAddress,
  ) async {
    try {
      final address = await _dataSource.generateStealthAddress(
        recipientAddress,
      );
      return Right(address);
    } on StateError catch (e) {
      return Left(ServerFailure(e.message));
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Map<String, dynamic>>> sendPrivateTransaction({
    required String from,
    required String to,
    required String amount,
    required String privacyLevel,
    String? memo,
  }) async {
    try {
      final result = await _dataSource.sendPrivateTransaction(
        from: from,
        to: to,
        amount: amount,
        privacyLevel: privacyLevel,
        memo: memo,
      );
      return Right(result);
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, TransferFeeQuote>> getTransferFee(
    String address,
  ) async {
    try {
      return Right(await _dataSource.getTransferFee(address));
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Map<String, dynamic>>> sponsorGas({
    required String walletAddress,
    required Map<String, dynamic> userOp,
  }) async {
    try {
      final result = await _dataSource.sponsorGas(
        walletAddress: walletAddress,
        userOp: userOp,
      );
      return Right(result);
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Map<String, dynamic>>> submitUserOp({
    required Map<String, dynamic> userOp,
  }) async {
    try {
      final result = await _dataSource.submitUserOp(userOp: userOp);
      return Right(result);
    } on DioException catch (e) {
      return Left(DioErrorMapper.map(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }
}
