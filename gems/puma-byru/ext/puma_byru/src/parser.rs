//! Puma's HTTP request parser: the state machine Ragel 6.10 makes of
//! upstream's `ext/puma_http11/http11_parser.rl` (and the
//! `http11_parser_common.rl` it includes), as `http11_parser.c` runs it,
//! with the length checks `puma_http11.c`'s callbacks make.
//!
//! The machine is the one in the C. Upstream ships it as `-G2` code, gotos
//! a state each; [`tables`] is the same machine as Ragel writes it with
//! `-T0`, tables and a loop over them, from the same `.rl` files
//! (`tables.sh` writes it again, and checks that Ragel 6.10's `-G2` output
//! from them is the `http11_parser.c` upstream ships). [`Parser::execute`]
//! is that loop, and the actions are the `.rl` file's, one for one.
//!
//! What the C callbacks do to Ruby objects — set a key in the request Hash,
//! join a duplicate header, keep the body — is Ruby, in
//! `lib/puma/puma_http11.rb`, replaying the [`Event`]s an `execute` answers
//! in the order the C made its calls. What the C raises from a callback is
//! an event too, the last one.

mod tables;

use std::collections::HashMap;

use tables::{
    ACTIONS, INDEX_OFFSETS, INDICIES, KEY_OFFSETS, RANGE_LENGTHS, SINGLE_LENGTHS, TRANS_ACTIONS,
    TRANS_KEYS, TRANS_TARGS,
};

/// `puma_parser_start`.
const START: i32 = 1;
/// `puma_parser_first_final`.
const FIRST_FINAL: i32 = 46;
/// `puma_parser_error`.
const ERROR: i32 = 0;

/// `DEF_MAX_LENGTH`'s limits, as `puma_http11.c` defines them with no
/// `PUMA_*_MAX_LENGTH` given at compile time, with the names its messages
/// print.
pub const FIELD_NAME: (&str, usize) = ("FIELD_NAME", 256);
pub const FIELD_VALUE: (&str, usize) = ("FIELD_VALUE", 80 * 1024);
pub const REQUEST_URI: (&str, usize) = ("REQUEST_URI", 1024 * 12);
pub const FRAGMENT: (&str, usize) = ("FRAGMENT", 1024);
pub const REQUEST_PATH: (&str, usize) = ("REQUEST_PATH", 8192);
pub const QUERY_STRING: (&str, usize) = ("QUERY_STRING", 1024 * 10);

/// What one `execute` saw, in the order the C made the calls.
#[derive(Debug, PartialEq, Eq)]
pub enum Event {
    /// `request_method`: `REQUEST_METHOD`.
    Method(Vec<u8>),
    /// `request_uri`: `REQUEST_URI`.
    Uri(Vec<u8>),
    /// `fragment`: `FRAGMENT`.
    Fragment(Vec<u8>),
    /// `request_path`: `REQUEST_PATH`.
    Path(Vec<u8>),
    /// `query_string`: `QUERY_STRING`.
    Query(Vec<u8>),
    /// `server_protocol`: `SERVER_PROTOCOL`.
    Protocol(Vec<u8>),
    /// `http_field`: a header's name, upcased, and its value with the
    /// spaces and tabs around it left out; the values of a name that came
    /// again, joined.
    Field(Vec<u8>, Vec<u8>),
    /// `header_done`: the bytes after the header, the body's start.
    Body(Vec<u8>),
    /// `VALIDATE_MAX_LENGTH` raised: the element's name, its limit and the
    /// length it was. The C raised out of `execute` here, so nothing after
    /// it happened, and the state and count stayed as they were before the
    /// call; so with the three below.
    TooLong(&'static str, usize, usize),
    /// `validate_ascii` raised, for a byte over 0x7f in the request URI or
    /// the fragment.
    NonAscii,
    /// `http_field` raised for a `Host`: a second one, or one
    /// `validate_host` refuses.
    InvalidHost,
    /// `rb_str_new` raised for a length under 0: see [`span`].
    Negative,
}

/// `puma_parser`'s state, but for the Ruby objects.
#[derive(Debug, Default)]
pub struct Parser {
    cs: i32,
    body_start: usize,
    nread: usize,
    mark: usize,
    field_start: usize,
    field_len: usize,
    query_start: usize,
}

impl Parser {
    /// A parser as `HttpParser_alloc` leaves it.
    pub fn new() -> Parser {
        let mut parser = Parser::default();
        parser.init();
        parser
    }

    /// `puma_parser_init`. `query_start` is left as it was, as the C leaves
    /// it.
    pub fn init(&mut self) {
        self.cs = START;
        self.body_start = 0;
        self.mark = 0;
        self.nread = 0;
        self.field_len = 0;
        self.field_start = 0;
    }

    pub fn nread(&self) -> usize {
        self.nread
    }

    /// `puma_parser_has_error`.
    pub fn has_error(&self) -> bool {
        self.cs == ERROR
    }

    /// `puma_parser_is_finished`.
    pub fn is_finished(&self) -> bool {
        self.cs >= FIRST_FINAL
    }

    /// `puma_parser_execute` over `buffer` from `off`, with
    /// `puma_http11.c`'s callbacks: what they did, as [`Event`]s. `has_host`
    /// is whether the request Hash holds a `HTTP_HOST` already, from an
    /// earlier call, which makes any `Host` a second one.
    ///
    /// Headers come one [`Event::Field`] a name, in the order each name
    /// first came, its values joined by `", "` as `http_field` joins a
    /// duplicate to the first: a request of eighty thousand header lines is
    /// a few events, not eighty thousand.
    ///
    /// # Panics
    ///
    /// If `off` is past the buffer's end, which `HttpParser_execute` raises
    /// for before calling it.
    pub fn execute(&mut self, buffer: &[u8], off: usize, mut has_host: bool) -> Vec<Event> {
        assert!(off <= buffer.len(), "offset past end of buffer");
        let mut out = Out::default();
        let pe = buffer.len();
        let mut p = off;
        let mut cs = self.cs;

        // Ragel's `-T0` driver for `%% write exec;`.
        'out: {
            if p == pe || cs == ERROR {
                break 'out;
            }
            loop {
                let state = cs as usize;
                let byte = buffer[p];
                let mut keys = usize::from(KEY_OFFSETS[state]);
                let mut trans = usize::from(INDEX_OFFSETS[state]);
                let mut matched = false;

                let klen = usize::from(SINGLE_LENGTHS[state]);
                if klen > 0 {
                    let singles = &TRANS_KEYS[keys..keys + klen];
                    if let Ok(at) = singles.binary_search(&byte) {
                        trans += at;
                        matched = true;
                    } else {
                        keys += klen;
                        trans += klen;
                    }
                }
                if !matched {
                    let klen = usize::from(RANGE_LENGTHS[state]);
                    if klen > 0 {
                        let ranges = &TRANS_KEYS[keys..keys + 2 * klen];
                        let found = ranges
                            .chunks_exact(2)
                            .position(|range| range[0] <= byte && byte <= range[1]);
                        match found {
                            Some(at) => trans += at,
                            None => trans += klen,
                        }
                    }
                }

                let trans = usize::from(INDICIES[trans]);
                cs = i32::from(TRANS_TARGS[trans]);

                let acts = usize::from(TRANS_ACTIONS[trans]);
                if acts != 0 {
                    let count = usize::from(ACTIONS[acts]);
                    for &action in &ACTIONS[acts + 1..=acts + count] {
                        match action {
                            // mark, start_value
                            0 | 4 => self.mark = p,
                            // start_field
                            1 => self.field_start = p,
                            // snake_upcase_field: write_value does it
                            2 => {}
                            // write_field
                            3 => self.field_len = p.wrapping_sub(self.field_start),
                            // write_value
                            5 => {
                                let end = self.field_start.wrapping_add(self.field_len);
                                let name = match span(buffer, self.field_start, end, FIELD_NAME) {
                                    Ok(name) => name,
                                    Err(long) => return out.raised(long),
                                };
                                let value = match span(buffer, self.mark, p, FIELD_VALUE) {
                                    Ok(value) => value,
                                    Err(long) => return out.raised(long),
                                };
                                let name: Vec<u8> = name.iter().map(snake_upcase).collect();
                                let value = trim_ows(value);
                                if name == b"HOST" {
                                    if has_host || !(value.is_empty() || valid_host(value)) {
                                        return out.raised(Event::InvalidHost);
                                    }
                                    has_host = true;
                                }
                                out.field(name, value);
                            }
                            // request_method
                            6 => match buffer.get(self.mark..p) {
                                Some(method) => out.events.push(Event::Method(method.to_vec())),
                                None => return out.raised(Event::Negative),
                            },
                            // request_uri, fragment, request_path, query_string
                            7 | 8 | 10 | 12 => {
                                let (from, limit, event): (usize, _, fn(Vec<u8>) -> Event) =
                                    match action {
                                        7 => (self.mark, REQUEST_URI, Event::Uri),
                                        8 => (self.mark, FRAGMENT, Event::Fragment),
                                        10 => (self.query_start, QUERY_STRING, Event::Query),
                                        _ => (self.mark, REQUEST_PATH, Event::Path),
                                    };
                                let bytes = match span(buffer, from, p, limit) {
                                    Ok(bytes) => bytes,
                                    Err(long) => return out.raised(long),
                                };
                                if matches!(action, 7 | 8) && !bytes.is_ascii() {
                                    return out.raised(Event::NonAscii);
                                }
                                out.events.push(event(bytes.to_vec()));
                            }
                            // start_query
                            9 => self.query_start = p,
                            // server_protocol
                            11 => match buffer.get(self.mark..p) {
                                Some(name) => out.events.push(Event::Protocol(name.to_vec())),
                                None => return out.raised(Event::Negative),
                            },
                            // done
                            13 => {
                                self.body_start = p + 1;
                                out.events.push(Event::Body(buffer[p + 1..pe].to_vec()));
                                p += 1;
                                break 'out;
                            }
                            _ => unreachable!("Ragel wrote no action {action}"),
                        }
                    }
                }

                if cs == ERROR {
                    break 'out;
                }
                p += 1;
                if p == pe {
                    break 'out;
                }
            }
        }

        if !self.has_error() {
            self.cs = cs;
        }
        self.nread += p - off;
        out.events
    }
}

/// The events of one `execute` as they are made.
#[derive(Default)]
struct Out {
    events: Vec<Event>,
    /// Each header name's [`Event::Field`], by its index in `events`.
    fields: HashMap<Vec<u8>, usize>,
}

impl Out {
    /// `http_field`'s value for `name`: the first, or joined to the first.
    fn field(&mut self, name: Vec<u8>, value: &[u8]) {
        if let Some(&at) = self.fields.get(&name) {
            if let Event::Field(_, joined) = &mut self.events[at] {
                joined.extend_from_slice(b", ");
                joined.extend_from_slice(value);
            }
        } else {
            self.fields.insert(name.clone(), self.events.len());
            self.events.push(Event::Field(name, value.to_vec()));
        }
    }

    /// The events, a raise last.
    fn raised(mut self, raise: Event) -> Vec<Event> {
        self.events.push(raise);
        self.events
    }
}

/// The bytes from `from` to `to`, or, over `VALIDATE_MAX_LENGTH`'s limit,
/// the event that raises. An `execute` after one that raised can find a mark
/// past where it is, as the C moves its marks before it raises: a length
/// under 0, which the C reads as a `size_t`, over every limit.
fn span<'a>(
    buffer: &'a [u8],
    from: usize,
    to: usize,
    (name, max): (&'static str, usize),
) -> Result<&'a [u8], Event> {
    let len = to.wrapping_sub(from);
    buffer
        .get(from..to)
        .filter(|_| len <= max)
        .ok_or(Event::TooLong(name, max, len))
}

/// `snake_upcase_table`: capitalizes lower-case ASCII, turns dashes into
/// underscores and underscores into commas.
fn snake_upcase(c: &u8) -> u8 {
    match *c {
        b'_' => b',',
        b'-' => b'_',
        c => c.to_ascii_uppercase(),
    }
}

/// `validate_host`, of a value that is not empty: a bracketed address of
/// hexadecimal digits, colons and dots, or a name of unreserved characters
/// and percent escapes; then, optionally, a colon and a port, whose digits
/// may be missing.
fn valid_host(host: &[u8]) -> bool {
    let rest = if let Some(address) = host.strip_prefix(b"[") {
        let Some(end) = address.iter().position(|&c| c == b']') else {
            return false;
        };
        let valid = |c: &u8| c.is_ascii_hexdigit() || matches!(c, b':' | b'.');
        if end == 0 || !address[..end].iter().all(valid) {
            return false;
        }
        &address[end + 1..]
    } else {
        let end = host.iter().position(|&c| c == b':').unwrap_or(host.len());
        let mut name = &host[..end];
        if name.is_empty() {
            return false;
        }
        while let Some((&c, rest)) = name.split_first() {
            name = match (c, rest) {
                (b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'.' | b'_' | b'~' | b'-', _) => rest,
                (b'%', [a, b, rest @ ..]) if a.is_ascii_hexdigit() && b.is_ascii_hexdigit() => rest,
                _ => return false,
            };
        }
        &host[end..]
    };
    match rest {
        [] => true,
        [b':', port @ ..] => port.iter().all(u8::is_ascii_digit),
        _ => false,
    }
}

/// `http_field`'s trimming of `is_ows` bytes, spaces and tabs, from both
/// ends.
fn trim_ows(mut value: &[u8]) -> &[u8] {
    while let [rest @ .., b' ' | b'\t'] = value {
        value = rest;
    }
    while let [b' ' | b'\t', rest @ ..] = value {
        value = rest;
    }
    value
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(parser: &mut Parser, text: &str) -> Vec<Event> {
        parser.execute(text.as_bytes(), 0, false)
    }

    #[test]
    fn a_request_line_and_headers() {
        let mut parser = Parser::new();
        let events = run(
            &mut parser,
            "GET /a/b?c=d#frag HTTP/1.1\r\nx-real_Ip:  1.2.3.4 \r\nHost: h\r\n\r\nbody",
        );
        assert!(parser.is_finished());
        assert!(!parser.has_error());
        assert_eq!(parser.nread(), 61);
        assert_eq!(
            events,
            vec![
                Event::Method(b"GET".to_vec()),
                Event::Path(b"/a/b".to_vec()),
                Event::Query(b"c=d".to_vec()),
                Event::Uri(b"/a/b?c=d".to_vec()),
                Event::Fragment(b"frag".to_vec()),
                Event::Protocol(b"HTTP/1.1".to_vec()),
                Event::Field(b"X_REAL,IP".to_vec(), b"1.2.3.4".to_vec()),
                Event::Field(b"HOST".to_vec(), b"h".to_vec()),
                Event::Body(b"body".to_vec()),
            ]
        );
    }

    #[test]
    fn a_request_in_pieces() {
        let mut parser = Parser::new();
        let whole = b"GET / HTTP/1.1\r\nHost: h\r\n\r\n";
        let first = parser.execute(&whole[..18], 0, false);
        assert_eq!(parser.nread(), 18);
        assert!(!parser.is_finished());
        assert_eq!(first.last(), Some(&Event::Protocol(b"HTTP/1.1".to_vec())));
        let rest = parser.execute(whole, 18, false);
        assert!(parser.is_finished());
        assert_eq!(parser.nread(), whole.len());
        assert_eq!(
            rest,
            vec![
                Event::Field(b"HOST".to_vec(), b"h".to_vec()),
                Event::Body(Vec::new()),
            ]
        );
    }

    #[test]
    fn duplicate_headers_are_joined_in_order() {
        let mut parser = Parser::new();
        let events = run(
            &mut parser,
            "GET / HTTP/1.1\r\nA: 1\r\nB: 2\r\na: 3\r\nA:4\r\n\r\n",
        );
        assert_eq!(
            events[4..6],
            [
                Event::Field(b"A".to_vec(), b"1, 3, 4".to_vec()),
                Event::Field(b"B".to_vec(), b"2".to_vec()),
            ]
        );
    }

    #[test]
    fn a_host_is_one_valid_host() {
        for (host, valid) in [
            ("", true),
            ("example.com", true),
            ("a_b~c-d.e:80", true),
            ("h:", true),
            ("%41b", true),
            ("[::1]:80", true),
            ("[::ffff:1.2.3.4]", true),
            (":80", false),
            ("%4", false),
            ("%4g", false),
            ("a b", false),
            ("a/b", false),
            ("u@h", false),
            ("h:8o", false),
            ("h:80:80", false),
            ("[]", false),
            ("[::1", false),
            ("[::g]", false),
            ("[::1]80", false),
        ] {
            let mut parser = Parser::new();
            let events = run(
                &mut parser,
                &format!("GET / HTTP/1.1\r\nHost: {host} \r\n\r\n"),
            );
            let raised = events.last() == Some(&Event::InvalidHost);
            assert_eq!(raised, !valid, "{host:?}");
            assert_eq!(parser.nread() == 0, raised, "{host:?}");
        }
    }

    #[test]
    fn a_second_host_raises() {
        let request = "GET / HTTP/1.1\r\nHost: h\r\nA: 1\r\nhost:\r\nB: 2\r\n\r\n";
        let events = run(&mut Parser::new(), request);
        assert_eq!(events[5], Event::Field(b"A".to_vec(), b"1".to_vec()));
        assert_eq!(events[6..], [Event::InvalidHost]);
        let events = Parser::new().execute(request.as_bytes(), 0, true);
        assert_eq!(events[4..], [Event::InvalidHost]);
    }

    #[test]
    fn a_mark_left_past_the_end_is_a_length_under_0() {
        let mut parser = Parser::new();
        let request = b"GET / HTTP/1.1\r\nHost: a b\r\n\r\n";
        assert!(parser.execute(&request[..2], 0, false).is_empty());
        let first = parser.execute(request, 2, false);
        assert_eq!(first.last(), Some(&Event::InvalidHost));
        assert_eq!(parser.execute(request, 2, false), [Event::Negative]);
    }

    #[test]
    fn a_uri_is_ascii_and_a_version_two_digits() {
        for request in ["GET /\u{e9} HTTP/1.1\r\n", "GET /#\u{e9} HTTP/1.1\r\n"] {
            let events = run(&mut Parser::new(), request);
            assert_eq!(events.last(), Some(&Event::NonAscii), "{request:?}");
        }
        for version in ["11.1", "1.10", "1.", ".1"] {
            let mut parser = Parser::new();
            run(&mut parser, &format!("GET / HTTP/{version}\r\n\r\n"));
            assert!(parser.has_error(), "{version}");
        }
    }

    #[test]
    fn errors_stop_the_machine() {
        let mut parser = Parser::new();
        run(&mut parser, "GET / HTTP/1.1\r\nBad Header: x\r\n\r\n");
        assert!(parser.has_error());
        assert!(!parser.is_finished());
    }

    #[test]
    fn a_long_field_name_stops_where_the_c_raised() {
        let mut parser = Parser::new();
        let name = "A".repeat(257);
        let events = run(&mut parser, &format!("GET / HTTP/1.1\r\n{name}: x\r\n\r\n"));
        assert_eq!(events.last(), Some(&Event::TooLong("FIELD_NAME", 256, 257)));
        assert_eq!(parser.nread(), 0);
        assert!(!parser.has_error() && !parser.is_finished());
    }
}
