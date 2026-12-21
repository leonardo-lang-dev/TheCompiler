# core.xml — a minimal, pure-Leonardo XML parser.
#
# Scoped to what a REST API's response bodies actually look like (this
# module's first real consumer is packages/s3, whose
# ListBucketResult/ListAllMyBucketsResult/Error response shapes are
# flat-to-modestly-nested elements with plain text leaves, no
# attributes anyone needs the VALUE of, no namespaces, no processing
# instructions beyond the leading `<?xml ... ?>` prolog). Deliberately
# NOT a general-purpose, spec-complete XML/DOM implementation — same
# "Leonardo prima, C solo se irriducibile" scoping call `core.yaml`'s own
# header comment already documents for its own "subset, not the full
# spec" choice. Attributes are recognized (so the parser doesn't choke
# on `<Tag attr="val">`) but their VALUES are discarded — nothing in
# this module's first consumer needs one; a real use turns up only once
# something actually reads an attribute, matching this codebase's own
# "don't build for a hypothetical" convention.
#
# Mirrors core.json.leo's own architecture: a single recursive tagged
# tree type (interface, not type — needs methods), position-carrying
# parse-result types instead of multi-return (`ElemAt`), and the same
# "n threaded as a parameter, not re-scanned via s.len() at every
# recursion level" discipline.
module core.xml

import core.strings
import core.bytes

public interface XmlElement
    String: tag
    String: text
    Array(XmlElement): children

    # First direct child with this tag name, if any. Does not search
    # grandchildren — every real caller (S3's flat response shapes) only
    # ever needs one level.
    public sync fn child(name: String) -> Option(XmlElement)
        Int: i = 0
        Int: n = children.len()
        loop
            match i >= n
                true => break
                false =>
                    match children.get(i).tag == name
                        true => return Some(children.get(i))
                        false => ()
            i = i + 1
        return None

    # Every direct child with this tag name, in document order — the
    # shape a repeated element list (`<Contents>...</Contents>` inside
    # `<ListBucketResult>`) needs.
    public sync fn children_named(name: String) -> Array(XmlElement)
        Array(XmlElement): out = []
        Int: i = 0
        Int: n = children.len()
        loop
            match i >= n
                true => break
                false =>
                    match children.get(i).tag == name
                        true => out.append(children.get(i))
                        false => ()
            i = i + 1
        return out

    # Convenience: `child(name)`'s text, or "" if absent — the common
    # case (`elem.text_of("Key")`) without an intermediate Option match.
    public sync fn text_of(name: String) -> String
        match child(name)
            Some(e: XmlElement) => return e.text
            None => return ""

type XmlError(message: String)

# ── Byte classification ─────────────────────────────────────────────────────

fn is_ws(b: Int) -> Bool
    return b == 32 or b == 9 or b == 10 or b == 13

fn is_name_char(b: Int) -> Bool
    return (b >= 97 and b <= 122) or (b >= 65 and b <= 90) or (b >= 48 and b <= 57) or b == 45 or b == 95 or b == 46 or b == 58

fn skip_ws(s: String, n: Int, pos: Int) -> Int
    Int: i = pos
    loop
        match i >= n
            true => break
            false => ()
        match is_ws(s.byte_at(i))
            true =>
                i = i + 1
            false => break
    return i

# ── Entity decoding ──────────────────────────────────────────────────────────

fn decode_entities(raw: String) -> String
    String: out = ""
    Int: n = raw.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match raw.byte_at(i) == 38
            false =>
                out = out + core.strings.char_at(raw, i)
                i = i + 1
            true =>
                match core.strings.index_of_from(raw, ";", i)
                    None =>
                        out = out + core.strings.char_at(raw, i)
                        i = i + 1
                    Some(semi: Int) =>
                        String: ent = raw.substring(i + 1, semi)
                        Bool: matched = true
                        match ent
                            "lt" =>
                                out = out + "<"
                            "gt" =>
                                out = out + ">"
                            "amp" =>
                                out = out + "&"
                            "quot" =>
                                out = out + "\""
                            "apos" =>
                                out = out + "'"
                            _ =>
                                match decode_numeric_entity(ent)
                                    Some(ch: String) =>
                                        out = out + ch
                                    None =>
                                        matched = false
                                        out = out + core.strings.char_at(raw, i)
                        match matched
                            true =>
                                i = semi + 1
                            false =>
                                i = i + 1
    return out

fn decode_numeric_entity(ent: String) -> Option(String)
    match ent.len() > 1 and ent.byte_at(0) == 35
        false => return None
        true =>
            match ent.byte_at(1) == 120 or ent.byte_at(1) == 88
                true => return decode_codepoint(ent.substring(2, ent.len()), 16)
                false => return decode_codepoint(ent.substring(1, ent.len()), 10)

fn decode_codepoint(digits: String, base: Int) -> Option(String)
    match digits.len() == 0
        true => return None
        false => ()
    Int: cp = 0
    Int: i = 0
    Int: n = digits.len()
    loop
        match i >= n
            true => break
            false => ()
        Int: v = hex_val(digits.byte_at(i))
        match v < 0 or v >= base
            true => return None
            false => ()
        cp = cp * base + v
        i = i + 1
    return Some(utf8_of(cp))

sync fn hex_val(b: Int) -> Int
    return when
        b >= 48 and b <= 57 => b - 48
        b >= 97 and b <= 102 => b - 97 + 10
        b >= 65 and b <= 70 => b - 65 + 10
        _ => -1

# UTF-8 encode a Unicode code point (BMP range — same scope core.json's
# own utf8_of already commits to for \u escapes).
fn utf8_of(cp: Int) -> String
    match cp < 128
        true =>
            Byte: b0 = cp as Byte
            return b0 as String
        false =>
            match cp < 2048
                true =>
                    Byte: b0 = (192 + (cp / 64)) as Byte
                    Byte: b1 = (128 + (cp % 64)) as Byte
                    return (b0 as String) + (b1 as String)
                false =>
                    Byte: b0 = (224 + (cp / 4096)) as Byte
                    Byte: b1 = (128 + ((cp / 64) % 64)) as Byte
                    Byte: b2 = (128 + (cp % 64)) as Byte
                    return (b0 as String) + (b1 as String) + (b2 as String)

# ── Position-carrying parse results (no multi-return — core.json.leo's
# own ValueAt/StrAt idiom) ───────────────────────────────────────────────────

type ElemAt(ok: Bool, value: XmlElement, pos: Int)

fn empty_element_named(tag: String) -> XmlElement
    Array(XmlElement): no_children = []
    return XmlElement(tag: tag, text: "", children: no_children)

# Skips `<!-- ... -->`. `pos` must already be past the opening `<!--`.
fn skip_comment(s: String, n: Int, pos: Int) -> Int
    match core.strings.index_of_from(s, "-->", pos)
        Some(e: Int) => return e + 3
        None => return n

# Skips a `<?...?>` processing instruction (the `<?xml version="1.0"?>`
# prolog, most commonly). `pos` must already be past the opening `<?`.
fn skip_pi(s: String, n: Int, pos: Int) -> Int
    match core.strings.index_of_from(s, "?>", pos)
        Some(e: Int) => return e + 2
        None => return n

# Skips attributes up to (and past) the element's closing `>` or the
# self-closing `/>`. Returns the position right after that `>`, and
# whether it was self-closing.
type AttrsAt(pos: Int, self_closing: Bool)

fn skip_attrs(s: String, n: Int, pos: Int) -> AttrsAt
    Int: i = pos
    loop
        Int: j = skip_ws(s, n, i)
        i = j
        match i >= n
            true => return AttrsAt(pos: i, self_closing: false)
            false => ()
        match s.byte_at(i) == 47 and i + 1 < n and s.byte_at(i + 1) == 62
            true => return AttrsAt(pos: i + 2, self_closing: true)
            false => ()
        match s.byte_at(i) == 62
            true => return AttrsAt(pos: i + 1, self_closing: false)
            false => ()
        # attribute name
        Int: k = i
        loop
            match k >= n or not is_name_char(s.byte_at(k))
                true => break
                false =>
                    k = k + 1
        Int: eq = skip_ws(s, n, k)
        match eq < n and s.byte_at(eq) == 61
            false =>
                i = k
            true =>
                Int: qpos = skip_ws(s, n, eq + 1)
                match qpos < n and (s.byte_at(qpos) == 34 or s.byte_at(qpos) == 39)
                    false =>
                        i = qpos
                    true =>
                        Byte: qbyte = s.byte_at(qpos) as Byte
                        String: qchar = qbyte as String
                        match core.strings.index_of_from(s, qchar, qpos + 1)
                            Some(closepos: Int) =>
                                i = closepos + 1
                            None =>
                                i = n
    return AttrsAt(pos: n, self_closing: false)

# `pos` must point at the opening `<` of an element start-tag.
fn parse_element(s: String, n: Int, pos: Int) -> Result(ElemAt)
    match pos >= n or s.byte_at(pos) != 60
        true => return Err(XmlError(message: "expected '<' at position " + (pos as String)))
        false => ()
    Int: name_start = pos + 1
    Int: name_end = name_start
    loop
        match name_end >= n or not is_name_char(s.byte_at(name_end))
            true => break
            false =>
                name_end = name_end + 1
    match name_end == name_start
        true => return Err(XmlError(message: "expected an element name at position " + (name_start as String)))
        false => ()
    String: tag = s.substring(name_start, name_end)
    AttrsAt: attrs = skip_attrs(s, n, name_end)
    match attrs.self_closing
        true => return Ok(ElemAt(ok: true, value: empty_element_named(tag), pos: attrs.pos))
        false => return parse_content(s, n, attrs.pos, tag)

# Parses everything between an already-consumed opening `<tag ...>` and
# its matching `</tag>`, returning the built element positioned just
# past the closing tag.
fn parse_content(s: String, n: Int, pos: Int, tag: String) -> Result(ElemAt)
    String: text = ""
    Array(XmlElement): children = []
    Int: i = pos
    loop
        match i >= n
            true => return Err(XmlError(message: "unterminated element <" + tag + ">"))
            false => ()
        Int: lt = find_lt_or_end(s, n, i)
        match lt > i
            true =>
                text = text + decode_entities(s.substring(i, lt))
            false => ()
        match lt >= n
            true => return Err(XmlError(message: "unterminated element <" + tag + ">"))
            false => ()
        # s.byte_at(lt) == '<'
        match starts_with_at(s, n, lt, "</")
            true =>
                Int: close_name_start = lt + 2
                Int: close_name_end = close_name_start
                loop
                    match close_name_end >= n or not is_name_char(s.byte_at(close_name_end))
                        true => break
                        false =>
                            close_name_end = close_name_end + 1
                String: close_name = s.substring(close_name_start, close_name_end)
                Int: gt = skip_ws(s, n, close_name_end)
                match close_name != tag
                    true => return Err(XmlError(message: "mismatched closing tag </" + close_name + "> for <" + tag + ">"))
                    false => ()
                match gt < n and s.byte_at(gt) == 62
                    false => return Err(XmlError(message: "malformed closing tag for <" + tag + ">"))
                    true => return Ok(ElemAt(ok: true, value: XmlElement(tag: tag, text: core.strings.trim(text), children: children), pos: gt + 1))
            false =>
                match starts_with_at(s, n, lt, "<!--")
                    true =>
                        i = skip_comment(s, n, lt + 4)
                    false =>
                        match starts_with_at(s, n, lt, "<![CDATA[")
                            true =>
                                Int: cstart = lt + 9
                                match core.strings.index_of_from(s, "]]>", cstart)
                                    Some(cend: Int) =>
                                        text = text + s.substring(cstart, cend)
                                        i = cend + 3
                                    None => return Err(XmlError(message: "unterminated CDATA section"))
                            false =>
                                match starts_with_at(s, n, lt, "<?")
                                    true =>
                                        i = skip_pi(s, n, lt + 2)
                                    false =>
                                        match parse_element(s, n, lt)
                                            Err(e: XmlError) => return Err(e)
                                            Ok(r: ElemAt) =>
                                                children.append(r.value)
                                                i = r.pos
    return Err(XmlError(message: "unreachable"))

fn find_lt_or_end(s: String, n: Int, from: Int) -> Int
    match core.strings.index_of_from(s, "<", from)
        Some(p: Int) => return p
        None => return n

fn starts_with_at(s: String, n: Int, at: Int, prefix: String) -> Bool
    Int: plen = prefix.len()
    match at + plen > n
        true => return false
        false => return s.substring(at, at + plen) == prefix

# Parses a complete XML document: an optional `<?xml ...?>` prolog,
# optional leading comments/whitespace, then exactly one root element.
# Trailing content after the root element is ignored (no real S3
# response has any).
public fn parse(text: String) -> Result(XmlElement)
    Int: n = text.len()
    Int: i = skip_ws(text, n, 0)
    loop
        match i >= n
            true => return Err(XmlError(message: "empty XML document"))
            false => ()
        match starts_with_at(text, n, i, "<?")
            true =>
                i = skip_ws(text, n, skip_pi(text, n, i + 2))
            false =>
                match starts_with_at(text, n, i, "<!--")
                    true =>
                        i = skip_ws(text, n, skip_comment(text, n, i + 4))
                    false => break
    match parse_element(text, n, i)
        Err(e: XmlError) => return Err(e)
        Ok(r: ElemAt) => return Ok(r.value)
