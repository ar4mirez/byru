//! The formats nearly every program writes, `"%%%02X" % n` and its like, in
//! one pass: `String.__format__` in `core/string.rb` asks this first, and
//! formats with its `Formatter` whatever this answers None for. That is any
//! form not named at [`plain`], and every one that raises, warns or calls a
//! method, so nothing has been done yet when this declines.

/// An argument, read.
#[derive(Clone, Copy)]
pub enum Arg<'a> {
    Int(i64),
    /// A String's bytes, which may be appended to the format as they are.
    Str(&'a [u8]),
}

/// `format` over `args`, or None. What it takes: `%%`, and flags, a width and
/// a precision of up to four digits each, in that order, before
///
/// - `s` for a String, ASCII if it has a width or a precision, since those
///   count characters;
/// - `d`, `i` and `u` for an Integer, and `x`, `X`, `o`, `b` and `B` for one
///   that is not negative, since those write a negative one's complement;
///
/// with exactly as many arguments as there are directives. `format` is valid
/// in an encoding whose characters hold no `%` but the character `%`.
pub fn plain(format: &[u8], args: &[Arg<'_>]) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(format.len() + 16);
    let mut args = args.iter();
    let mut at = 0;
    while at < format.len() {
        let rest = &format[at..];
        let Some(literal) = rest.iter().position(|&b| b == b'%') else {
            out.extend_from_slice(rest);
            break;
        };
        out.extend_from_slice(&rest[..literal]);
        at += literal + 1;
        if format.get(at) == Some(&b'%') {
            out.push(b'%');
            at += 1;
            continue;
        }
        let mut flags = Flags::default();
        loop {
            match format.get(at)? {
                b'-' => flags.left = true,
                b'+' => flags.plus = true,
                b' ' => flags.space = true,
                b'0' => flags.zero = true,
                b'#' => flags.alternate = true,
                _ => break,
            }
            at += 1;
        }
        let width = number(format, &mut at)?.unwrap_or(0);
        let mut precision = None;
        if format.get(at) == Some(&b'.') {
            at += 1;
            precision = Some(number(format, &mut at)?.unwrap_or(0));
        }
        let conversion = *format.get(at)?;
        at += 1;
        match (conversion, *args.next()?) {
            (b's', Arg::Str(text)) => {
                if (width > 0 || precision.is_some()) && !text.is_ascii() {
                    return None;
                }
                let text = &text[..precision.unwrap_or(text.len()).min(text.len())];
                let fill = width.saturating_sub(text.len());
                if !flags.left {
                    pad(&mut out, b' ', fill);
                }
                out.extend_from_slice(text);
                if flags.left {
                    pad(&mut out, b' ', fill);
                }
            }
            (_, Arg::Int(n)) => integer(&mut out, conversion, n, &flags, width, precision)?,
            _ => return None,
        }
    }
    args.next().is_none().then_some(out)
}

#[derive(Default)]
struct Flags {
    left: bool,
    plus: bool,
    space: bool,
    zero: bool,
    alternate: bool,
}

/// The digits at `at`, moving past them: Some(None) when there are none, and
/// None when there are more than four, before reading any: a width too big for
/// CRuby is the Formatter's to refuse.
fn number(format: &[u8], at: &mut usize) -> Option<Option<usize>> {
    let digits = format[*at..]
        .iter()
        .take_while(|b| b.is_ascii_digit())
        .count();
    if digits > 4 {
        return None;
    }
    let value = format[*at..*at + digits]
        .iter()
        .fold(0, |n, &b| n * 10 + usize::from(b - b'0'));
    *at += digits;
    Some((digits > 0).then_some(value))
}

fn pad(out: &mut Vec<u8>, with: u8, count: usize) {
    out.resize(out.len() + count, with);
}

fn integer(
    out: &mut Vec<u8>,
    conversion: u8,
    n: i64,
    flags: &Flags,
    width: usize,
    precision: Option<usize>,
) -> Option<()> {
    let (base, prefix): (u64, &[u8]) = match conversion {
        b'd' | b'i' | b'u' => (10, b""),
        b'x' => (16, b"0x"),
        b'X' => (16, b"0X"),
        b'o' => (8, b"0"),
        b'b' => (2, b"0b"),
        b'B' => (2, b"0B"),
        _ => return None,
    };
    if n < 0 && base != 10 {
        return None;
    }
    let letters: &[u8; 16] = if conversion == b'X' {
        b"0123456789ABCDEF"
    } else {
        b"0123456789abcdef"
    };
    let mut buffer = [0; 64];
    let mut start = buffer.len();
    let mut left = n.unsigned_abs();
    loop {
        start -= 1;
        buffer[start] = letters[(left % base) as usize];
        left /= base;
        if left == 0 {
            break;
        }
    }
    // A zero at precision 0 is no digits at all, except that `#` keeps
    // octal's leading zero.
    if n == 0 && precision == Some(0) && !(base == 8 && flags.alternate) {
        start = buffer.len();
    }
    let digits = &buffer[start..];
    let mut zeros = precision.unwrap_or(0).saturating_sub(digits.len());
    // Octal's prefix is a leading zero, which a precision may have written.
    let prefix = if flags.alternate && n != 0 && !(base == 8 && zeros > 0) {
        prefix
    } else {
        b""
    };
    let sign: &[u8] = match n {
        ..=-1 => b"-",
        _ if flags.plus => b"+",
        _ if flags.space => b" ",
        _ => b"",
    };
    let mut fill = width.saturating_sub(sign.len() + prefix.len() + zeros + digits.len());
    if flags.zero && !flags.left && precision.is_none() {
        zeros += std::mem::take(&mut fill);
    }
    if !flags.left {
        pad(out, b' ', fill);
    }
    out.extend_from_slice(sign);
    out.extend_from_slice(prefix);
    pad(out, b'0', zeros);
    out.extend_from_slice(digits);
    if flags.left {
        pad(out, b' ', fill);
    }
    Some(())
}

#[cfg(test)]
mod tests {
    use super::{Arg, plain};

    fn text(format: &str, args: &[Arg<'_>]) -> Option<String> {
        plain(format.as_bytes(), args).map(|out| String::from_utf8(out).unwrap())
    }

    #[test]
    fn formats_what_it_takes() {
        let int = |format, n| text(format, &[Arg::Int(n)]).unwrap();
        assert_eq!(int("%%%02X", 10), "%0A");
        assert_eq!(int("[%+6d]", 42), "[   +42]");
        assert_eq!(int("[%-6d]", -42), "[-42   ]");
        assert_eq!(int("%06d", -42), "-00042");
        assert_eq!(int("%06.3d", -42), "  -042");
        assert_eq!(int("%#010x", 255), "0x000000ff");
        assert_eq!(int("%#.4o", 8), "0010");
        assert_eq!(int("%#.0o|%%", 0), "0|%");
        assert_eq!(int("%.0d", 0), "");
        assert_eq!(int("%d", i64::MIN), "-9223372036854775808");
        assert_eq!(
            text("%5.1s|%-3s|", &[Arg::Str(b"ab"), Arg::Str(b"c")]).unwrap(),
            "    a|c  |"
        );
        assert_eq!(text("é%s", &[Arg::Str("ü".as_bytes())]).unwrap(), "éü");
    }

    #[test]
    fn declines_the_rest() {
        for format in [
            "%",
            "%5",
            "%-%",
            "%x",
            "%c",
            "%f",
            "%*d",
            "%1$d",
            "%<a>d",
            "%{a}",
            "%5-d",
            "%10000d",
            "%.5",
            "%s",
            "%d %d",
            "none",
            "%\n",
            "%99999999999d",
            "%-99999999999d",
            "%.99999999999d",
        ] {
            assert_eq!(text(format, &[Arg::Int(-1)]), None, "{format}");
        }
        assert_eq!(text("%5s", &[Arg::Str("é".as_bytes())]), None);
        assert_eq!(text("%d", &[Arg::Str(b"1")]), None);
    }
}
