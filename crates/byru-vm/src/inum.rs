//! `String#to_i`, `hex`, `oct` and `Kernel#Integer`: the Integer a String's
//! bytes spell. CRuby's `rb_int_parse_cstr` (`bignum.c`), rule for rule.
//!
//! The time: a number that fits in 64 bits is one pass. A longer one is
//! linear in its digits when the base is a power of two; in any other base it
//! is cut into pieces that are joined in pairs, so it grows as `num-bigint`'s
//! multiplication does: about as the 1.5th power of the digits, where one
//! more digit at a time would be the square.

use num_bigint::{BigInt, BigUint};

/// An Integer read, in the smaller form that holds it.
#[derive(Debug, PartialEq)]
pub enum Reading {
    Small(i64),
    Big(BigInt),
}

/// A base that is not one: what CRuby calls an "invalid radix".
#[derive(Debug, PartialEq)]
pub struct BadRadix(pub i32);

/// The number `text` starts with, or 0; when `strict`, the number it is from
/// end to end, or `None`.
///
/// A `base` of 0 or less is chosen by the prefix, and is `-base` without one:
/// 10 for 0 and -1.
pub fn read(text: &[u8], mut base: i32, strict: bool) -> Result<Option<Reading>, BadRadix> {
    let nothing = Ok((!strict).then_some(Reading::Small(0)));
    // A NUL is what CRuby finds past the end.
    let at = |index: usize| text.get(index).copied().unwrap_or(0);
    let mut index = text.iter().take_while(|&&byte| space(byte)).count();
    let negative = at(index) == b'-';
    index += usize::from(matches!(at(index), b'+' | b'-'));
    // Nothing but these is no number whatever the base; an empty String is
    // one only after the base is looked at.
    if index == text.len() && index > 0 {
        return nothing;
    }
    let zero = at(index) == b'0' && index + 1 < text.len();
    let named = match at(index + 1) {
        b'x' | b'X' if zero => Some(16),
        b'b' | b'B' if zero => Some(2),
        b'o' | b'O' if zero => Some(8),
        b'd' | b'D' if zero => Some(10),
        _ => None,
    };
    if let Some(named) = named.filter(|&named| base <= 0 || base == named) {
        base = named;
        index += 2;
        if index == text.len() {
            return nothing;
        }
    } else if base <= 0 {
        base = match base {
            _ if zero => 8,
            0 | -1 => 10,
            _ => base.wrapping_neg(),
        };
    }
    if !(2..=36).contains(&base) {
        return Err(BadRadix(base));
    }
    let base = base as u32;
    if at(index) == b'0' && index + 1 < text.len() {
        // Leading zeros and single underscores among them, to the last one
        // when the number ends there: `0_` ends in its underscore.
        let mut underscores = 0;
        loop {
            index += 1;
            match at(index) {
                b'0' => underscores = 0,
                b'_' if underscores == 0 => underscores = 1,
                _ => break,
            }
        }
        if at(index) == 0 || space(at(index)) {
            index -= 1;
        }
    }
    let digit = |byte: u8| char::from(byte).to_digit(base);
    if digit(at(index)).is_none() {
        return nothing;
    }
    let start = index;
    let mut value = Some(0_u64);
    let mut underscored = false;
    let mut after_underscore = false;
    while let Some(&byte) = text.get(index) {
        if let Some(digit) = digit(byte) {
            value = value
                .and_then(|value| value.checked_mul(base.into()))
                .and_then(|value| value.checked_add(digit.into()));
            after_underscore = false;
        } else if byte == b'_' && !after_underscore {
            underscored = true;
            after_underscore = true;
        } else {
            break;
        }
        index += 1;
    }
    if strict {
        let mut rest = text[index..].iter().skip_while(|&&byte| space(byte));
        // CRuby reads a number with an underscore, or past 64 bits, as a C
        // string, so there a NUL is the end: `Integer("1_0\0x")` is 10.
        let ended = match rest.next() {
            None => true,
            Some(&byte) => byte == 0 && (underscored || value.is_none()),
        };
        if after_underscore || !ended {
            return Ok(None);
        }
    }
    let magnitude = match value {
        Some(value) => match i64::try_from(value) {
            Ok(small) => return Ok(Some(Reading::Small(if negative { -small } else { small }))),
            Err(_) => BigUint::from(value),
        },
        None => {
            let digits = text[start..index].iter().filter_map(|&byte| digit(byte));
            let digits: Vec<u8> = digits.map(|digit| digit as u8).collect();
            join(&digits, base, PIECE)
        }
    };
    let value = BigInt::from(magnitude);
    Ok(Some(Reading::Big(if negative { -value } else { value })))
}

/// How many digits `num-bigint` reads at once. Its own reading takes the
/// square of the digits: 0.9 s for a million, and 0.1 s in pieces. From 500 to
/// 8,000 digits a piece makes no difference to speak of.
const PIECE: usize = 4_000;

/// The number whose digits these are, the most significant first, read `size`
/// at a time.
fn join(digits: &[u8], base: u32, size: usize) -> BigUint {
    let piece = |digits| BigUint::from_radix_be(digits, base).expect("digits of the base");
    if base.is_power_of_two() || digits.len() <= size {
        return piece(digits);
    }
    // The least significant piece first, each worth `power` of the one before.
    let mut pieces: Vec<BigUint> = digits.rchunks(size).map(piece).collect();
    let mut power = BigUint::from(base).pow(size as u32);
    loop {
        pieces = pieces
            .chunks(2)
            .map(|pair| match pair {
                [low, high] => high * &power + low,
                _ => pair[0].clone(),
            })
            .collect();
        if pieces.len() == 1 {
            return pieces.remove(0);
        }
        power = &power * &power;
    }
}

/// `ISSPACE`.
fn space(byte: u8) -> bool {
    matches!(byte, b' ' | b'\t'..=b'\r')
}

#[cfg(test)]
mod tests {
    use super::{BadRadix, Reading, join, read};

    fn small(n: i64) -> Option<Reading> {
        Some(Reading::Small(n))
    }

    #[test]
    fn a_prefix_counts_where_the_base_allows_it() {
        for (text, base, value) in [
            ("0x1f", 16, 31),
            ("0x1f", 0, 31),
            ("0x1f", -8, 31),
            ("0x1f", 10, 0),
            ("0b1", 16, 0xb1),
            ("0x0x1", 16, 0),
            ("0x_1", 16, 0),
            ("017", 0, 15),
            ("17", -8, 15),
            ("08", 0, 0),
            ("-0D1_9z", 10, -19),
        ] {
            assert_eq!(
                read(text.as_bytes(), base, false),
                Ok(small(value)),
                "{text:?}"
            );
        }
    }

    #[test]
    fn strict_wants_a_number_from_end_to_end() {
        for text in [
            "", " ", "-", "0x", "0x ", "_1", "1_", "0_", "1__0", "0__1", "- 1", "1 2", "1\0",
        ] {
            assert_eq!(read(text.as_bytes(), 0, true), Ok(None), "{text:?}");
        }
        for (text, value) in [(" -1_0\n", -10), ("0", 0), ("0_7", 7), ("1_0\0x", 10)] {
            assert_eq!(read(text.as_bytes(), 0, true), Ok(small(value)), "{text:?}");
        }
    }

    #[test]
    fn the_base_is_looked_at_when_there_is_something_to_read() {
        assert_eq!(read(b"1", 1, false), Err(BadRadix(1)));
        assert_eq!(read(b"", 37, true), Err(BadRadix(37)));
        assert_eq!(read(b"-", 37, false), Ok(small(0)));
        assert_eq!(read(b"1", i32::MIN, true), Err(BadRadix(i32::MIN)));
    }

    #[test]
    fn a_number_past_sixty_four_bits_keeps_every_digit() {
        assert_eq!(
            read(b"-9223372036854775807", 10, true),
            Ok(small(-i64::MAX))
        );
        for text in [
            "-9223372036854775808",
            "18446744073709551615",
            "18446744073709551616",
        ] {
            match read(text.as_bytes(), 10, true) {
                Ok(Some(Reading::Big(n))) => assert_eq!(n.to_string(), text),
                other => panic!("{other:?}"),
            }
        }
    }

    #[test]
    fn pieces_join_into_the_number_read_whole() {
        let digits: Vec<u8> = (0..40).map(|n| (n * 5 + n / 3 + 1) % 7).collect();
        for length in 1..=digits.len() {
            let digits = &digits[..length];
            assert_eq!(join(digits, 7, 3), join(digits, 7, length), "{length}");
        }
    }
}
