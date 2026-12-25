use rustpush::Reaction;

/// Computes the exact UTF-16 code-unit length (`amrln`) expected by
/// `OpenBubbles/rustpush` (`src/imessage/messages.rs:2237`).
///
/// - Whole-message tapbacks (`part_index.is_none()`) return `None`
///   (wire representation: `u64::MAX`).
/// - Part-targeted tapbacks return `Some(utf16_len.max(1))`.
pub fn calculate_tapback_utf16_length(target_text: String, part_index: Option<i32>) -> Option<u64> {
    if part_index.is_none() {
        return None;
    }
    Some((target_text.encode_utf16().count() as u64).max(1))
}

/// Maps an iMessage associated-message command code (`amt`) into a
/// `(rustpush::Reaction, enable)` pair.
pub(crate) fn decode_reaction_command(amt: i32, emoji: Option<String>) -> Option<(Reaction, bool)> {
    let (enable, idx) = if (2000..3000).contains(&amt) {
        (true, amt - 2000)
    } else if (3000..4000).contains(&amt) {
        (false, amt - 3000)
    } else {
        return None;
    };
    let reaction = match (idx, emoji) {
        (0, _) => Reaction::Heart,
        (1, _) => Reaction::Like,
        (2, _) => Reaction::Dislike,
        (3, _) => Reaction::Laugh,
        (4, _) => Reaction::Emphasize,
        (5, _) => Reaction::Question,
        (6, Some(em)) if !em.is_empty() => Reaction::Emoji(em),
        _ => return None,
    };
    Some((reaction, enable))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whole_message_returns_none() {
        assert_eq!(calculate_tapback_utf16_length("hello".to_string(), None), None);
    }

    #[test]
    fn ascii_part_length() {
        assert_eq!(calculate_tapback_utf16_length("hello".to_string(), Some(0)), Some(5));
    }

    #[test]
    fn empty_part_clamps_to_one() {
        assert_eq!(calculate_tapback_utf16_length("".to_string(), Some(0)), Some(1));
    }

    #[test]
    fn emoji_uses_utf16_code_units() {
        // 👍 is U+1F44D -> 2 UTF-16 code units (surrogate pair)
        assert_eq!(calculate_tapback_utf16_length("👍".to_string(), Some(0)), Some(2));
        // "hi 👍!" -> 2 + 1 + 2 + 1 = 6 UTF-16 code units
        assert_eq!(calculate_tapback_utf16_length("hi 👍!".to_string(), Some(0)), Some(6));
    }

    #[test]
    fn decodes_standard_and_emoji_reactions() {
        let (_, enable) = decode_reaction_command(2000, None).unwrap();
        assert!(enable);
        let (_, enable_rm) = decode_reaction_command(3001, None).unwrap();
        assert!(!enable_rm);
        assert!(decode_reaction_command(2006, None).is_none());
        assert!(decode_reaction_command(2006, Some("🔥".to_string())).is_some());
    }
}
