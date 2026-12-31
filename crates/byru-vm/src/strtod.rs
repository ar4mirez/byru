//! `String#to_f` and `Kernel#Float`: the number a String's bytes spell, in
//! time that grows with their length.
//!
//! The rounding is `str::parse`'s, which is to the nearest `f64`, a tie to the
//! even one. What is here is which digits CRuby reads, because it does not read
//! them all: `ruby_strtod` (`missing/dtoa.c`) ignores a fraction past some
//! sixty digits and holds an exponent to 19999, and `rb_cstr_to_dbl`
//! (`object.c`) copies a number with an underscore or anything else after it
//! into a buffer of sixty characters, and drops the digits that do not fit
//! even before the point: `("1" * 100 + "x").to_f` is 1.1111111111111112e+59.

/// How many digits `strtod` reads before it stops looking at a fraction, and
/// how many characters of a number are copied: `DBL_DIG * 4`.
const DIGITS: usize = 60;
/// The copy's length once it has an exponent: `DBL_DIG * 4 + 10`, less a NUL.
const WITH_EXPONENT: usize = 69;
/// The largest exponent `strtod` reads. A longer one is this one.
const EXPONENT: i32 = 19_999;

/// What [`read`] made of a String.
#[derive(Debug, PartialEq)]
pub struct Reading {
    /// `None` when the text is not a number from end to end and had to be.
    pub value: Option<f64>,
    /// What CRuby warns is "out of range", in order: a number too large for a
    /// Float, or too small for one and not zero.
    pub out_of_range: Vec<String>,
}

/// `rb_cstr_to_dbl`: the number `text` starts with, or 0.0; when `strict`,
/// the number it is.
pub fn read(text: &[u8], strict: bool) -> Reading {
    let mut out_of_range = Vec::new();
    // `Float()` refuses a NUL; for `to_f` it is where a C string ends.
    let nul = text.iter().position(|&byte| byte == 0);
    if strict && nul.is_some() {
        return Reading {
            value: None,
            out_of_range,
        };
    }
    let text = &text[..nul.unwrap_or(text.len())];
    let text = &text[text.iter().take_while(|&&byte| space(byte)).count()..];
    let hex = |text: &[u8]| matches!(text, [b'0', b'x' | b'X', ..]);
    if !strict && hex(text) {
        return Reading {
            value: Some(0.0),
            out_of_range,
        };
    }
    let (mut value, mut end) = strtod(text, &mut out_of_range);
    let mut valid = end > 0;
    if valid && end < text.len() {
        let copied = copy(text, end, strict);
        valid = copied.is_some();
        if let Some(copied) = copied {
            (value, end) = strtod(&copied, &mut out_of_range);
            valid = end > 0 && copied[end..].iter().all(|&byte| space(byte));
        }
    }
    Reading {
        value: (valid || !strict).then_some(value),
        out_of_range,
    }
}

/// The copy `rb_cstr_to_dbl` reads again when `strtod` stopped at `end`,
/// before the end of `text`: without its underscores and extra leading zeros,
/// and cut to fit. `None` when `strict` and something is out of place.
fn copy(text: &[u8], end: usize, strict: bool) -> Option<Vec<u8>> {
    let at = |index: usize| text.get(index).copied().unwrap_or(0);
    let zeros = |from: usize| from + text[from..].iter().take_while(|&&b| b == b'0').count();
    let mut out = Vec::with_capacity(WITH_EXPONENT);
    let mut room = DIGITS;
    let mut index = 0;
    let mut hex = false;
    if matches!(at(0), b'+' | b'-') {
        out.push(at(0));
        index = 1;
    }
    if at(index) == b'0' {
        out.push(b'0');
        index += 1;
        if matches!(at(index), b'x' | b'X') {
            out.push(b'x');
            index += 1;
            hex = true;
        }
        index = zeros(index);
    }
    let fits = end.saturating_sub(index).min(room - out.len());
    out.extend_from_slice(&text[index..index + fits]);
    index += fits;
    let exponent = if hex { b'p' } else { b'e' };
    let digit = |byte: u8, hex: bool| {
        if hex {
            byte.is_ascii_hexdigit()
        } else {
            byte.is_ascii_digit()
        }
    };
    let mut previous = out.last().copied().unwrap_or(0);
    let mut point = false;
    let refused = |out| if strict { None } else { Some(out) };
    while index < text.len() {
        if at(index) == b'_' {
            index += 1;
            if !digit(previous, hex) || !digit(at(index), hex) {
                return refused(out);
            }
        }
        previous = at(index);
        index += 1;
        if room == DIGITS && previous.to_ascii_lowercase() == exponent {
            room = WITH_EXPONENT;
            out.push(previous);
            if matches!(at(index), b'+' | b'-') {
                previous = at(index);
                out.push(previous);
                index += 1;
            }
            if at(index) == b'0' {
                previous = b'0';
                out.push(previous);
                index = zeros(index);
            }
            hex = false;
            continue;
        }
        if space(previous) {
            if !text[index..].iter().all(|&byte| space(byte)) {
                return refused(out);
            }
            index = text.len();
        } else if previous == b'.' && !point {
            point = true;
        } else if !digit(previous, hex) {
            return refused(out);
        }
        if out.len() < room {
            out.push(previous);
        }
    }
    Some(out)
}

/// `ruby_strtod`: the number `text` starts with and where it ends, which is 0
/// when it starts with none.
fn strtod(text: &[u8], out_of_range: &mut Vec<String>) -> (f64, usize) {
    let start = usize::from(matches!(text.first(), Some(b'+' | b'-')));
    let (value, length, zero) = if matches!(text[start..], [b'0', b'x' | b'X', ..]) {
        hexadecimal(&text[start + 2..]).map_or((0.0, 0, true), |(v, n, z)| (v, n + 2, z))
    } else {
        decimal(&text[start..])
    };
    if length == 0 {
        return (0.0, 0);
    }
    let end = start + length;
    if value.is_infinite() || (value == 0.0 && !zero) {
        let shown = String::from_utf8_lossy(&text[..end.min(20)]);
        out_of_range.push(format!("{shown}{}", if end > 20 { "..." } else { "" }));
    }
    let value = if text[0] == b'-' { -value } else { value };
    (value, end)
}

/// A decimal number without its sign: its value, its length, and whether every
/// digit read was a zero.
fn decimal(text: &[u8]) -> (f64, usize, bool) {
    let at = |index: usize| text.get(index).copied().unwrap_or(0);
    let digits = |from: usize| {
        text[from..]
            .iter()
            .take_while(|b| b.is_ascii_digit())
            .count()
    };
    let mut end = digits(0);
    // Digits from the first that is not a zero. One in the fraction counts
    // when a digit that is not a zero follows it.
    let mut count = end - text[..end].iter().take_while(|&&b| b == b'0').count();
    let mut read = end;
    if at(end) == b'.' {
        let fraction = digits(end + 1);
        if end + fraction == 0 {
            return (0.0, 0, true);
        }
        end += 1;
        read = end;
        let mut waiting = 0;
        for &byte in &text[end..end + fraction] {
            if count > DIGITS {
                break;
            }
            read += 1;
            waiting += 1;
            if byte != b'0' {
                count += if count == 0 { 1 } else { waiting };
                waiting = 0;
            }
        }
        end += fraction;
    } else if end == 0 {
        return (0.0, 0, true);
    }
    let mantissa = end;
    let mut exponent = 0;
    if matches!(at(end), b'e' | b'E') {
        let from = end + 1 + usize::from(matches!(at(end + 1), b'+' | b'-'));
        let length = digits(from.min(text.len()));
        if length > 0 {
            for &byte in &text[from..from + length] {
                exponent = (exponent * 10 + i32::from(byte - b'0')).min(EXPONENT);
            }
            if at(end + 1) == b'-' {
                exponent = -exponent;
            }
            end = from + length;
        }
    }
    if count == 0 {
        return (0.0, end, true);
    }
    let ascii = |bytes| std::str::from_utf8(bytes).expect("digits, a point and an exponent");
    let value = if read == mantissa && exponent.abs() < EXPONENT {
        ascii(&text[..end]).parse()
    } else {
        format!("{}e{exponent}", ascii(&text[..read])).parse()
    };
    (value.expect("a decimal number"), end, false)
}

/// What follows `0x`, likewise, or `None` when it is no number.
///
/// The digits are added up in a Float, each worth a sixteenth of the one
/// before, so past fifty-three bits every addition rounds and the answer is
/// that sum's, not the nearest Float's: `Float("0x1.000000000000081p0")` is 1.0.
fn hexadecimal(text: &[u8]) -> Option<(f64, usize, bool)> {
    let at = |index: usize| text.get(index).copied().unwrap_or(0);
    let digit = |index: usize| char::from(at(index)).to_digit(16);
    if digit(0).is_none() && at(0) != b'.' {
        return None;
    }
    let zeros = |from: usize| text[from..].iter().take_while(|&&b| b == b'0').count();
    let (mut sum, mut place, mut power) = (0.0, 1.0, -4_i64);
    let mut index = zeros(0);
    while let Some(value) = digit(index) {
        sum += place * f64::from(value);
        power += 4;
        place /= 16.0;
        index += 1;
    }
    if at(index) == b'.' {
        index += 1;
        if power < 0 {
            // Leading zeros after the point move the power, not the sum.
            let skipped = zeros(index);
            index += skipped;
            power -= 4 * skipped as i64;
        }
        while let Some(value) = digit(index) {
            sum += place * f64::from(value);
            place /= 16.0;
            index += 1;
        }
    }
    if matches!(at(index), b'p' | b'P') {
        index += 1;
        let negative = at(index) == b'-';
        index += usize::from(matches!(at(index), b'+' | b'-'));
        if !at(index).is_ascii_digit() {
            return None;
        }
        let mut exponent = 0_i64;
        while at(index).is_ascii_digit() {
            exponent = exponent
                .saturating_mul(10)
                .saturating_add(i64::from(at(index) - b'0'));
            index += 1;
        }
        power = power.saturating_add(if negative { -exponent } else { exponent });
    }
    // Past these the answer is infinite or zero whatever the sum.
    let value = crate::interp::ldexp(sum, power.clamp(-5000, 5000) as i32);
    Some((value, index, sum == 0.0))
}

/// `ISSPACE`.
fn space(byte: u8) -> bool {
    matches!(byte, b' ' | b'\t'..=b'\r')
}

#[cfg(test)]
mod tests {
    use super::read;

    fn to_f(text: &str) -> f64 {
        read(text.as_bytes(), false).value.expect("a Float")
    }

    fn float(text: &str) -> Option<f64> {
        read(text.as_bytes(), true).value
    }

    #[test]
    fn digits_past_the_limits_are_dropped_as_cruby_drops_them() {
        let ones = "1".repeat(100);
        assert_eq!(to_f(&ones), 1.111_111_111_111_111e99);
        assert_eq!(to_f(&format!("{ones}x")), 1.111_111_111_111_111_2e59);
        assert_eq!(
            float(&format!("1_{ones}")),
            Some(1.111_111_111_111_111_2e59)
        );
        // The exponent is held to 19999, so these are not 1.0.
        let zeros = "0".repeat(20_001);
        assert_eq!(to_f(&format!("0.{zeros}1e20002")), 0.001);
        assert_eq!(to_f(&format!("1{zeros}e-20001")), 100.0);
    }

    #[test]
    fn strict_wants_a_number_from_end_to_end() {
        for text in [
            "", " ", ".", "1_", "_1", "1__0", "1e", "0x", "0x1p", "1 2", "1\0",
        ] {
            assert_eq!(float(text), None, "{text:?}");
        }
        for (text, value) in [("1.", 1.0), (" .5 ", 0.5), ("1_0.e5", 1e6)] {
            assert_eq!(float(text), Some(value), "{text:?}");
        }
    }

    // Miri cannot call libm's `ldexp`, which scales a hexadecimal number.
    #[test]
    #[cfg_attr(miri, ignore)]
    fn strict_reads_a_hexadecimal_number_from_end_to_end() {
        assert_eq!(float("-0x1.8p1"), Some(-3.0));
        assert_eq!(float("0x0_1"), None);
    }

    #[test]
    fn a_number_no_float_is_near_is_reported() {
        assert_eq!(read(b"1e400x", false).out_of_range, ["1e400", "1e400"]);
        assert_eq!(
            read(b"-1e-99999999999999999999", true).out_of_range,
            ["-1e-9999999999999999..."]
        );
        assert!(read(b"0e400", true).out_of_range.is_empty());
    }
}
