import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/services/station_archive_service.dart';
import '../../data/services/station_owner_api.dart';
import '../providers/station_archive_providers.dart';
import '../providers/station_owner_providers.dart';

/// "Permanent public archive": the notice, and the owner's yes or no. Same rules
/// as the website: shown only where the backend offers it, two equal buttons,
/// nothing chosen beforehand, and the full notice stays on screen until the
/// answer is signed, because the signature covers that exact text.
class StationArchiveCard extends ConsumerWidget {
  const StationArchiveCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(stationArchiveWalletProvider);
    final owner = wallet.hasError ? null : wallet.value;
    // Its own state per wallet: what one sent is never shown for another.
    return owner == null
        ? const SizedBox.shrink()
        : _ArchiveCard(key: ValueKey(owner), owner: owner);
  }
}

final _date = DateFormat('d MMM y');

String _dateOf(int seconds) =>
    _date.format(DateTime.fromMillisecondsSinceEpoch(seconds * 1000));

const _yesAgain =
    'Nothing new is being archived. Say yes again if you want to continue.';

String archiveStatusLine(ArchiveConsentView v) {
  if (v.answer == null) return 'Your answer: none yet. Nothing is archived.';
  final given = 'Your answer: ${v.answer}, given ${_dateOf(v.answeredAt!)}.';
  if (v.answer == 'no') return '$given No new days are archived.';
  if (v.stoppedByHand) {
    return '$given We have stopped archiving this station since then. $_yesAgain';
  }
  if (v.stationChanged) {
    return "$given The station's ownership or settings changed on the chain "
        'after that, so this yes has ended. $_yesAgain';
  }
  final day = v.firstArchivedDay;
  if (day == null) {
    return '$given The notice has changed since then. $_yesAgain';
  }
  if (!v.archiving) {
    return '$given No new days are archived. '
        '${v.cannotJoinBecause ?? 'The station is not active or cannot be checked right now.'}';
  }
  return '$given Archiving starts with '
      '${_date.format(DateTime.parse('${day}T00:00:00Z'))} (UTC).';
}

/// One honest line about an answer that was just sent. Null when the normal
/// status line says it all.
String? archiveSentLine(SentArchiveAnswer sent, ArchiveAnswerFate fate) {
  final word = '"${sent.word}"';
  return switch (fate) {
    ArchiveAnswerFate.inForce => null,
    ArchiveAnswerFate.stored =>
      'We have stored your $word.'
          '${sent.readAgain ? ' This page could not be loaded again to show it.' : ''}',
    ArchiveAnswerFate.overtaken =>
      'Your $word was not stored, because another answer arrived first.',
    ArchiveAnswerFate.lost =>
      'Your $word did not arrive and can no longer be stored. Nothing was '
          'changed.',
    ArchiveAnswerFate.mayArrive =>
      'Your $word has not arrived so far. It can still arrive until '
          '${DateFormat.Hm().format(DateTime.fromMillisecondsSinceEpoch((sent.expiresAt + archiveAnswerSettleSeconds) * 1000))}.',
    ArchiveAnswerFate.unknown =>
      sent.readAgain
          ? 'Your answer: unknown. We could not find out whether your $word '
                'arrived.'
          : 'Your answer: unknown. Checking whether your $word arrived…',
  };
}

/// Only for a failure before anything was sent, or a refusal by the server: in
/// both cases nothing was stored.
String _errorText(Object error) => error is ArchiveAnswerRefused
    ? error.message
    : stationOwnerErrorText(error);

class _ArchiveCard extends ConsumerStatefulWidget {
  const _ArchiveCard({super.key, required this.owner});
  final String owner;

  @override
  ConsumerState<_ArchiveCard> createState() => _ArchiveCardState();
}

class _ArchiveCardState extends ConsumerState<_ArchiveCard> {
  bool? _choice;
  bool _busy = false;
  String? _error;
  SentArchiveAnswer? _sent;

  Future<void> _readAgain() async {
    try {
      ref.invalidate(stationArchiveProvider(widget.owner));
      await ref.read(stationArchiveProvider(widget.owner).future);
    } catch (_) {
      // The card shows from the provider's state that it could not be read.
    }
  }

  Future<void> _check() async {
    if (_busy) return;
    setState(() => _busy = true);
    await _readAgain();
    if (!mounted) return;
    setState(() {
      _sent = _sent?.afterReading();
      _busy = false;
    });
  }

  Future<void> _send(ArchiveConsentView view, bool yes) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final sent = await ref
          .read(stationArchiveServiceProvider)
          .answer(view, yes: yes);
      if (!mounted) return;
      setState(() {
        _sent = sent;
        _choice = null;
      });
      await _readAgain();
      if (mounted) setState(() => _sent = sent.afterReading());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _errorText(e);
        // Another text, answer or wallet: start again from what is true now.
        if (e is ArchiveAnswerRefused) _choice = null;
      });
      if (e is ArchiveAnswerRefused) await _readAgain();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(stationArchiveProvider(widget.owner));
    final known = state.hasError ? null : state.value;
    final sent = _sent;
    // Hidden while first loading and where the backend does not offer it. A sent
    // answer whose fate is open stays on screen, whatever the next read says.
    if (sent == null && !state.hasError && known == null) {
      return const SizedBox.shrink();
    }
    final fate = sent?.fate(known);
    final line = sent == null ? null : archiveSentLine(sent, fate!);
    // Without a read after sending, what is on screen may be out of date: no
    // status and no buttons from it.
    final outdated =
        fate == ArchiveAnswerFate.unknown || fate == ArchiveAnswerFate.stored;
    final view = outdated ? null : known;
    final signIn =
        state.error is StationOwnerException &&
        (state.error! as StationOwnerException).refusal ==
            StationOwnerRefusal.loginRequired;
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Card(
        key: const Key('station-archive-card'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Permanent public archive',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              if (line != null) ...[const SizedBox(height: 8), Text(line)],
              if (view != null) ...[
                const SizedBox(height: 8),
                Text(archiveStatusLine(view)),
                const SizedBox(height: 16),
                ..._question(view),
              ] else if (line == null) ...[
                const SizedBox(height: 8),
                Text(
                  signIn
                      ? 'Sign in with this wallet to see the archive question.'
                      : 'Your archive answer cannot be shown right now. Please '
                            'try again later.',
                ),
              ],
              if (view == null || fate == ArchiveAnswerFate.mayArrive) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _busy ? null : _check,
                  child: Text(_busy ? 'Checking…' : 'Check again'),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _question(ArchiveConsentView view) {
    final running =
        view.answer == 'yes' &&
        !view.stoppedByHand &&
        !view.stationChanged &&
        view.firstArchivedDay != null;
    final choice = _choice;
    final stopping = view.answer == 'yes' && choice == false;
    void choose(bool yes) => setState(() {
      _choice = yes;
      _error = null;
    });
    const gap = SizedBox(height: 12);
    return [
      if (stopping) ...[
        const Text(
          'Stop archiving new days?',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        const Text(
          'No more days from this station will be archived after we receive '
          'your answer. If a day is being archived at that moment, it may still '
          'be added.',
        ),
        const SizedBox(height: 8),
        const Text(
          'Days already in the archive stay there. Nobody can take them back.',
        ),
        gap,
      ],
      Container(
        key: const Key('station-archive-notice'),
        padding: const EdgeInsets.only(left: 12),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              width: 3,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [for (final p in view.notice.paragraphs) Text(p)],
        ),
      ),
      const SizedBox(height: 16),
      if (choice == null) ...[
        if (view.canSayYes && !running) ...[
          OutlinedButton(
            onPressed: _busy ? null : () => choose(true),
            child: const Text('Yes, archive my readings'),
          ),
          const SizedBox(height: 8),
        ],
        if (view.answer != 'no')
          OutlinedButton(
            onPressed: _busy ? null : () => choose(false),
            child: Text(
              view.answer == 'yes'
                  ? 'Stop archiving new days'
                  : "No, don't archive them",
            ),
          ),
        if (!view.canSayYes && !running) ...[
          gap,
          Text(
            view.cannotJoinBecause ??
                'This station cannot join the archive right now.',
          ),
        ],
        gap,
        Text(
          view.answer == 'yes'
              ? 'Stopping keeps out new days. Days already archived stay public.'
              : 'Your answer is signed on this phone with the wallet that owns '
                    'this station. It moves no coins and sends no name or email.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ] else ...[
        Text(
          choice
              ? 'You chose: yes, archive my readings.'
              : stopping
              ? 'You chose: stop archiving new days.'
              : "You chose: no, don't archive them.",
        ),
        gap,
        OutlinedButton(
          onPressed: _busy ? null : () => _send(view, choice),
          child: Text(
            _busy
                ? 'Signing…'
                : stopping
                ? 'Sign and stop'
                : 'Sign my ${choice ? 'yes' : 'no'}',
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _choice = null;
                  _error = null;
                }),
          child: Text(stopping ? 'Keep archiving' : 'Back'),
        ),
      ],
    ];
  }
}
