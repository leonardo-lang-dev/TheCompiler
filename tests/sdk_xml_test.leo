# tests/sdk_xml_test.leo — core.xml (minimal XML parser).
#
# Cross-checked shapes: a flat element with attributes (attributes must
# not break parsing, even though their values are discarded), nested
# elements, repeated sibling elements (the `<Contents>` list shape
# packages/s3's ListBucketResult response actually has), a `<?xml?>`
# prolog + comments, entity decoding (named + numeric, decimal and
# hex), CDATA, and self-closing tags — plus two real AWS S3 API
# response bodies verbatim (a ListBucketResult and an Error), since
# that's this module's actual first consumer.
module tests.sdk_xml_test

import core.testing
import core.strings
import core.xml

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Flat element, plain text ─────────────────────────────────────────
    match core.xml.parse("<Name>hello</Name>")
        Err(e: XmlError) => t.assert_true("flat element parses (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("flat element tag", root.tag, "Name")
            t.assert_eq_string("flat element text", root.text, "hello")
            t.assert_eq_int("flat element has no children", root.children.len(), 0)

    # ── Attributes present but discarded (must not break parsing) ───────
    match core.xml.parse("<Tag a=\"1\" b='two words' c=nope>x</Tag>")
        Err(e: XmlError) => t.assert_true("attributes tolerated (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("attributed element text", root.text, "x")

    # ── Self-closing tag ──────────────────────────────────────────────────
    match core.xml.parse("<Empty/>")
        Err(e: XmlError) => t.assert_true("self-closing tag parses (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("self-closing tag name", root.tag, "Empty")
            t.assert_eq_string("self-closing tag has empty text", root.text, "")
            t.assert_eq_int("self-closing tag has no children", root.children.len(), 0)

    # ── Nested elements + child()/text_of() ──────────────────────────────
    match core.xml.parse("<Outer><Inner>value</Inner></Outer>")
        Err(e: XmlError) => t.assert_true("nested element parses (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_int("nested: one child", root.children.len(), 1)
            t.assert_eq_string("nested: text_of reaches inner text", root.text_of("Inner"), "value")
            match root.child("Missing")
                Some(e: XmlElement) => t.assert_true("child() returns None for a missing tag", false)
                None => t.assert_true("child() returns None for a missing tag", true)

    # ── Repeated siblings (the <Contents> list shape) ────────────────────
    match core.xml.parse("<List><Item>a</Item><Item>b</Item><Item>c</Item></List>")
        Err(e: XmlError) => t.assert_true("repeated siblings parse (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            Array(XmlElement): items = root.children_named("Item")
            t.assert_eq_int("children_named count", items.len(), 3)
            match items.len() == 3
                true =>
                    t.assert_eq_string("children_named[0]", items.get(0).text, "a")
                    t.assert_eq_string("children_named[1]", items.get(1).text, "b")
                    t.assert_eq_string("children_named[2]", items.get(2).text, "c")
                false => ()

    # ── Prolog + comments ─────────────────────────────────────────────────
    match core.xml.parse("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!-- leading comment -->\n<Root>ok</Root>")
        Err(e: XmlError) => t.assert_true("prolog+comment tolerated (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("prolog+comment: root text", root.text, "ok")

    # ── Entity decoding: named + numeric (decimal and hex) ───────────────
    match core.xml.parse("<E>&lt;a&gt; &amp; &quot;b&quot; &apos;c&apos; &#65;&#x42;</E>")
        Err(e: XmlError) => t.assert_true("entity decoding tolerated (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("entity decoding", root.text, "<a> & \"b\" 'c' AB")

    # ── CDATA ──────────────────────────────────────────────────────────────
    match core.xml.parse("<C><![CDATA[<not-a-tag> & raw]]></C>")
        Err(e: XmlError) => t.assert_true("CDATA tolerated (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("CDATA raw text preserved", root.text, "<not-a-tag> & raw")

    # ── Malformed input: mismatched closing tag must error, not crash ───
    match core.xml.parse("<A><B></A></B>")
        Err(e: XmlError) => t.assert_true("mismatched closing tag is rejected", true)
        Ok(root: XmlElement) => t.assert_true("mismatched closing tag is rejected", false)

    # ── Real S3 API response bodies (this module's actual first use) ────
    String: list_bucket_xml = core.strings.join([
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
        "<ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\">",
        "<Name>leo-test-bucket</Name>",
        "<Prefix></Prefix>",
        "<KeyCount>2</KeyCount>",
        "<MaxKeys>1000</MaxKeys>",
        "<IsTruncated>false</IsTruncated>",
        "<Contents><Key>hello.txt</Key><LastModified>2024-01-01T00:00:00.000Z</LastModified><ETag>&quot;abc123&quot;</ETag><Size>11</Size><StorageClass>STANDARD</StorageClass></Contents>",
        "<Contents><Key>dir/nested.bin</Key><LastModified>2024-01-02T00:00:00.000Z</LastModified><ETag>&quot;def456&quot;</ETag><Size>2048</Size><StorageClass>STANDARD</StorageClass></Contents>",
        "</ListBucketResult>"
    ], "")
    match core.xml.parse(list_bucket_xml)
        Err(e: XmlError) => t.assert_true("real ListBucketResult parses (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("ListBucketResult tag", root.tag, "ListBucketResult")
            t.assert_eq_string("ListBucketResult Name", root.text_of("Name"), "leo-test-bucket")
            t.assert_eq_string("ListBucketResult KeyCount", root.text_of("KeyCount"), "2")
            Array(XmlElement): contents = root.children_named("Contents")
            t.assert_eq_int("ListBucketResult Contents count", contents.len(), 2)
            match contents.len() == 2
                true =>
                    t.assert_eq_string("Contents[0] Key", contents.get(0).text_of("Key"), "hello.txt")
                    t.assert_eq_string("Contents[0] Size", contents.get(0).text_of("Size"), "11")
                    t.assert_eq_string("Contents[0] ETag (entity-decoded)", contents.get(0).text_of("ETag"), "\"abc123\"")
                    t.assert_eq_string("Contents[1] Key", contents.get(1).text_of("Key"), "dir/nested.bin")
                false => ()

    String: error_xml = core.strings.join([
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
        "<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message>",
        "<Key>missing.txt</Key><RequestId>ABC123</RequestId></Error>"
    ], "")
    match core.xml.parse(error_xml)
        Err(e: XmlError) => t.assert_true("real Error response parses (" + e.message + ")", false)
        Ok(root: XmlElement) =>
            t.assert_eq_string("Error Code", root.text_of("Code"), "NoSuchKey")
            t.assert_eq_string("Error Message", root.text_of("Message"), "The specified key does not exist.")

    t.print_summary("core.xml (minimal XML parser)")
    return t.failed
