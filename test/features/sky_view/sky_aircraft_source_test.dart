import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_aircraft_source.dart';
import 'package:wrfcoin_mobile/features/weather/domain/models/coarse_location.dart';

/// Replays a recorded-shape answer; never touches the network.
class _Feed implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int status = 200;
  Map<String, List<String>> headers = const {};
  String body = File('test/features/sky_view/fixtures/adsb_point_sample.json')
      .readAsStringSync();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      body,
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
        ...headers,
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Feed feed;
  late AdsbLolAircraftSource source;
  final arrived = DateTime.utc(2027, 1, 15, 5);

  setUp(() {
    feed = _Feed();
    source = AdsbLolAircraftSource(
      dio: Dio()..httpClientAdapter = feed,
      clock: () => arrived,
    );
  });

  test('asks for the 0.1° cell only, one decimal, no credentials', () async {
    // A precise fix goes through CoarseLocation, the only way in.
    final cell = CoarseLocation.round(37.81234, -122.45678);
    final snapshot = await source.fetch(cell);
    final request = feed.requests.single;
    expect(
      request.uri.toString(),
      'https://api.adsb.lol/v2/point/37.8/-122.5/40',
    );
    expect(request.uri.query, isEmpty);
    expect(request.method, 'GET');
    final names = request.headers.keys.map((k) => k.toLowerCase());
    expect(names, isNot(contains('authorization')));
    expect(names, isNot(contains('cookie')));
    expect(names, isNot(contains('x-api-key')));
    expect(snapshot.receivedAt, arrived);
    expect(snapshot.aircraft.map((a) => a.hex), ['fff001', 'fff002', 'fff007']);
  });

  test('negative zero and tiny values still print one decimal', () {
    expect(
      AdsbLolAircraftSource.pointUri(CoarseLocation.round(-0.04, 0.04)).path,
      '/v2/point/0.0/0.0/40',
    );
  });

  test('429 reports the Retry-After wait, clamped', () async {
    feed
      ..status = 429
      ..body = '{"error":"quota"}'
      ..headers = {
        'retry-after': ['7200'],
      };
    await expectLater(
      source.fetch(CoarseLocation.round(1, 2)),
      throwsA(
        isA<AircraftRateLimited>().having(
          (e) => e.retryAfter,
          'retryAfter',
          const Duration(hours: 2),
        ),
      ),
    );
    feed.headers = {
      'retry-after': ['1'],
    };
    await expectLater(
      source.fetch(CoarseLocation.round(1, 2)),
      throwsA(
        isA<AircraftRateLimited>().having(
          (e) => e.retryAfter,
          'retryAfter',
          const Duration(minutes: 1),
        ),
      ),
    );
    feed.headers = const {};
    await expectLater(
      source.fetch(CoarseLocation.round(1, 2)),
      throwsA(
        isA<AircraftRateLimited>().having(
          (e) => e.retryAfter,
          'retryAfter',
          const Duration(hours: 1),
        ),
      ),
    );
  });

  test('other failures are errors, not empty skies', () async {
    feed
      ..status = 503
      ..body = 'down';
    await expectLater(
      source.fetch(CoarseLocation.round(1, 2)),
      throwsA(isA<AircraftFeedError>()),
    );
  });

  test('a malformed body is an empty list', () async {
    feed.body = jsonEncode({'ac': 'nope'});
    final snapshot = await source.fetch(CoarseLocation.round(1, 2));
    expect(snapshot.aircraft, isEmpty);
  });
}
