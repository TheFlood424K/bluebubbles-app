/// Pure UTF-16 tapback range and associated-message command helpers matching
/// OpenBubbles/rustpush (`src/imessage/messages.rs`, `amrln` / `ReactMessageType`).
library;

/// Computed tapback span (`amrlc` location and `amrln` length in UTF-16 code units).
class TapbackSpan {
  const TapbackSpan({
    required this.location,
    required this.length,
    required this.isWholeMessage,
  });

  /// Always 0 for whole-part tapbacks.
  final int location;

  /// UTF-16 code-unit length (minimum 1) for part-targeted tapbacks, or `null`
  /// to signal whole-message (`u64::MAX` on the wire).
  final int? length;

  final bool isWholeMessage;

  /// Associated message key (`amk`) format expected by iMessage / rustpush.
  String formatAssociatedKey(String targetGuid, {int? partIndex}) {
    if (partIndex == null) return targetGuid;
    return 'p:$partIndex/$targetGuid';
  }
}

/// Computes the UTF-16 tapback span for [targetText] and optional [partIndex].
///
/// Mirrors `rustpush/src/imessage/messages.rs`:
/// - Whole-message tapbacks (`partIndex == null`) use `isWholeMessage = true`
///   (wire `amrln = u64::MAX`).
/// - Part-scoped tapbacks use UTF-16 code-unit length with a minimum of 1
///   (required for emoji/surrogate pairs and empty attachment parts).
///
/// Note: Dart's `String.length` counts UTF-16 code units directly, matching
/// Rust's `str::encode_utf16().count()`.
TapbackSpan calculateTapbackSpan(String targetText, {int? partIndex}) {
  if (partIndex == null) {
    return const TapbackSpan(location: 0, length: null, isWholeMessage: true);
  }
  final utf16Count = targetText.length;
  return TapbackSpan(
    location: 0,
    length: utf16Count < 1 ? 1 : utf16Count,
    isWholeMessage: false,
  );
}

/// Maps BlueBubbles reaction names (e.g. `love`, `-love`, `emoji`, `-emoji`)
/// to iMessage associated message type codes (`amt`) used by `rustpush`.
class TapbackCommand {
  const TapbackCommand({
    required this.code,
    required this.enable,
    required this.kind,
    this.emoji,
  });

  final int code;
  final bool enable;
  final String kind;
  final String? emoji;
}

const Map<String, int> _reactionIndices = {
  'love': 0,
  'heart': 0,
  'like': 1,
  'dislike': 2,
  'laugh': 3,
  'emphasize': 4,
  'question': 5,
  'emoji': 6,
};

const Map<int, String> _indexToBlueBubblesReaction = {
  0: 'love',
  1: 'like',
  2: 'dislike',
  3: 'laugh',
  4: 'emphasize',
  5: 'question',
  6: 'emoji',
};

TapbackCommand? reactionToTapbackCommand(String reaction, {String? emoji}) {
  final trimmed = reaction.trim().toLowerCase();
  if (trimmed.isEmpty) return null;
  final isRemove = trimmed.startsWith('-');
  final base = isRemove ? trimmed.substring(1) : trimmed;
  final idx = _reactionIndices[base];
  if (idx == null) return null;
  if (base == 'emoji' && (emoji == null || emoji.isEmpty)) return null;
  final code = (isRemove ? 3000 : 2000) + idx;
  return TapbackCommand(
    code: code,
    enable: !isRemove,
    kind: base,
    emoji: base == 'emoji' ? emoji : null,
  );
}

/// Converts an iMessage `amt` code back to a BlueBubbles reaction string
/// (e.g. `2000` -> `love`, `3001` -> `-like`, `2006` -> `emoji`).
String? tapbackCommandToReaction(int amt) {
  final bool isAdd = amt >= 2000 && amt < 3000;
  final bool isRemove = amt >= 3000 && amt < 4000;
  if (!isAdd && !isRemove) return null;
  final idx = amt % 1000;
  final name = _indexToBlueBubblesReaction[idx];
  if (name == null) return null;
  return isRemove ? '-$name' : name;
}
