import 'package:flutter/material.dart';

/// The numbered recovery words, 12 or 24, in reading order: across, then down.
///
/// As many columns as fit. With large text that is one, so a word is never
/// split over two lines, where it could be copied down wrongly.
class RecoveryWordList extends StatelessWidget {
  const RecoveryWordList({super.key, required this.words});

  final List<String> words;

  static const _style = TextStyle(height: 1.5, fontFamily: 'monospace');
  static const _gap = 16.0;

  /// BIP-39 English words have at most 8 letters.
  static const _widest = '24. mmmmmmmm';

  @override
  Widget build(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(
        text: _widest,
        style: DefaultTextStyle.of(context).style.merge(_style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final needed = painter.width.ceilToDouble();
    painter.dispose();

    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final columns = ((available + _gap) / (needed + _gap)).floor().clamp(
          1,
          4,
        );
        final width = (available - _gap * (columns - 1)) / columns;
        return Wrap(
          spacing: _gap,
          runSpacing: 8,
          children: [
            for (final (i, word) in words.indexed)
              SizedBox(
                // Rounding must not push the last column onto a new line.
                width: width.floorToDouble(),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text('${i + 1}. $word', style: _style, maxLines: 1),
                ),
              ),
          ],
        );
      },
    );
  }
}
