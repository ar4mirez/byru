//! `\X`: one extended grapheme cluster, by the rules of Unicode's UAX #29,
//! over the `Grapheme_Cluster_Break`, `InCB` and `Extended_Pictographic`
//! sets `tests/properties.txt` measured from CRuby.
//!
//! The rules are written out here and the sets are measured, so the Unicode
//! version is CRuby's for every character and the rules are the ones its
//! Onigmo builds `\X` from. `scripts/regexp-oracle.rb` checks the two
//! together only on its probe subjects, through the `\X` rows of
//! `tests/oracle.txt`; the cluster tests in `lib.rs` hold emoji sequences,
//! Hangul, regional indicators and GB9c, each as CRuby splits it.

use crate::property::{self, Property};
use crate::{Encoding, exec::Subject};

/// A character's `Grapheme_Cluster_Break` value, with `Other` for the rest.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Break {
    Cr,
    Lf,
    Control,
    Extend,
    Zwj,
    RegionalIndicator,
    Prepend,
    SpacingMark,
    L,
    V,
    T,
    Lv,
    Lvt,
    Other,
}

/// A character's `InCB` value, which only GB9c reads.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Incb {
    Consonant,
    Extend,
    Linker,
    None,
}

/// Everything the rules ask of one character.
#[derive(Clone, Copy)]
struct Char {
    gcb: Break,
    incb: Incb,
    pictographic: bool,
}

fn classify(c: char) -> Char {
    if c.is_ascii() {
        let gcb = match c {
            '\r' => Break::Cr,
            '\n' => Break::Lf,
            c if c.is_ascii_control() => Break::Control,
            _ => Break::Other,
        };
        return Char {
            gcb,
            incb: Incb::None,
            pictographic: false,
        };
    }
    const BREAKS: &[(Property, Break)] = &[
        (property::GRAPHEMECLUSTERBREAK_EXTEND, Break::Extend),
        (property::GRAPHEMECLUSTERBREAK_ZWJ, Break::Zwj),
        (
            property::GRAPHEMECLUSTERBREAK_SPACINGMARK,
            Break::SpacingMark,
        ),
        (property::GRAPHEMECLUSTERBREAK_CONTROL, Break::Control),
        (
            property::GRAPHEMECLUSTERBREAK_REGIONALINDICATOR,
            Break::RegionalIndicator,
        ),
        (property::GRAPHEMECLUSTERBREAK_PREPEND, Break::Prepend),
        (property::GRAPHEMECLUSTERBREAK_L, Break::L),
        (property::GRAPHEMECLUSTERBREAK_V, Break::V),
        (property::GRAPHEMECLUSTERBREAK_T, Break::T),
        (property::GRAPHEMECLUSTERBREAK_LV, Break::Lv),
        (property::GRAPHEMECLUSTERBREAK_LVT, Break::Lvt),
    ];
    let has = |set| property::contains(set, c);
    let gcb = BREAKS
        .iter()
        .find(|(set, _)| has(*set))
        .map_or(Break::Other, |&(_, gcb)| gcb);
    let incb = if has(property::INCB_LINKER) {
        Incb::Linker
    } else if has(property::INCB_CONSONANT) {
        Incb::Consonant
    } else if has(property::INCB_EXTEND) {
        Incb::Extend
    } else {
        Incb::None
    };
    Char {
        gcb,
        incb,
        pictographic: has(property::EXTENDEDPICTOGRAPHIC),
    }
}

/// Where the cluster that starts at `sp` ends, or `None` at the end of the
/// subject. Outside Unicode a cluster is a CRLF pair or one character, which is
/// Onigmo's `\X` for an encoding without Unicode's tables.
pub(crate) fn grapheme_end(haystack: Subject<'_>, sp: usize) -> Option<usize> {
    if !haystack.enc.unicode() {
        let (first, width) = haystack.next_char(sp)?;
        let end = sp + width;
        let crlf = first == '\r' && haystack.bytes.get(end) == Some(&b'\n');
        return Some(end + usize::from(crlf));
    }
    cluster_end(
        |at| haystack.next_char(at).map(|(c, width)| (Some(c), width)),
        sp,
        matches!(haystack.enc, Encoding::Wide(_)),
    )
}

/// Where the cluster that starts at `sp` ends, by UAX #29's rules, or `None`
/// when no character does. `next_char` reads the character at an offset and
/// how many bytes it takes, in whatever encoding holds the text, with `None`
/// for bytes that are no character, which join nothing before them: this is
/// `String#each_grapheme_cluster`'s way in as well as `\X`'s, and CRuby's
/// splits UTF-16 and UTF-32 too.
///
/// `wide` is those two. There Onigmo's `Prepend` takes any character after it,
/// a control or a CR included, and what extends that one follows: `U+0600 LF`
/// is one cluster in UTF-16 and two in UTF-8. Measured on ruby 4.0.9.
pub fn cluster_end(
    next_char: impl Fn(usize) -> Option<(Option<char>, usize)>,
    sp: usize,
    wide: bool,
) -> Option<usize> {
    let (first, width) = next_char(sp)?;
    let mut end = sp + width;
    let mut prev = classify(first.unwrap_or('\0'));
    // GB12 and GB13: how many regional indicators run back from here.
    let mut indicators = usize::from(prev.gcb == Break::RegionalIndicator);
    // GB11: an `Extended_Pictographic` then `Extend*`, and whether a ZWJ
    // has closed it.
    let mut pictograph = prev.pictographic;
    let mut joined = false;
    // GB9c: an `InCB=Consonant`, then `InCB=Extend` or `InCB=Linker`, and
    // whether a linker has been among them.
    let mut consonant = prev.incb == Incb::Consonant;
    let mut linked = false;
    while let Some((c, width)) = next_char(end) {
        let mut next = classify(c.unwrap_or('\0'));
        if wide
            && prev.gcb == Break::Prepend
            && matches!(next.gcb, Break::Control | Break::Cr | Break::Lf)
        {
            next.gcb = Break::Other;
        }
        if prev.gcb == Break::Prepend && c.is_none() {
            break;
        }
        if !joins(prev, next, indicators, joined, linked) {
            break;
        }
        end += width;
        indicators = if next.gcb == Break::RegionalIndicator {
            indicators + 1
        } else {
            0
        };
        (pictograph, joined) = match next.gcb {
            _ if next.pictographic => (true, false),
            Break::Extend if pictograph && !joined => (true, false),
            Break::Zwj if pictograph && !joined => (true, true),
            _ => (false, false),
        };
        (consonant, linked) = match next.incb {
            Incb::Consonant => (true, false),
            Incb::Linker if consonant => (true, true),
            Incb::Extend if consonant => (true, linked),
            _ => (false, false),
        };
        prev = next;
    }
    Some(end)
}

/// Whether no boundary falls between `prev` and `next`, given the state the
/// rules that look further back need. UAX #29's rules in their own order.
fn joins(prev: Char, next: Char, indicators: usize, joined: bool, linked: bool) -> bool {
    use Break::*;
    match (prev.gcb, next.gcb) {
        // GB3
        (Cr, Lf) => true,
        // GB4, GB5
        (Cr | Lf | Control, _) | (_, Cr | Lf | Control) => false,
        // GB6, GB7, GB8
        (L, L | V | Lv | Lvt) | (Lv | V, V | T) | (Lvt | T, T) => true,
        // GB9, GB9a, GB9b
        (_, Extend | Zwj | SpacingMark) | (Prepend, _) => true,
        // GB9c
        _ if linked && next.incb == Incb::Consonant => true,
        // GB11
        (Zwj, _) if joined && next.pictographic => true,
        // GB12, GB13
        (RegionalIndicator, RegionalIndicator) => indicators % 2 == 1,
        // GB999
        _ => false,
    }
}
