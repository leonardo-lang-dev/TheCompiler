# sdk_yaml_test.leo — coverage for core.yaml, the pure-Leonardo YAML-subset
# parser built for net.rest's route-declaration config files. Mirrors
# tests/sdk_json_test.leo's edge-case style (core.testing.TestReport,
# no sockets/files needed — pure in-memory parsing).
module tests.sdk_yaml_test

import core.yaml
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Scalar mapping ───────────────────────────────────────────────────
    match core.yaml.parse("name: leonardo\nversion: 1")
        Ok(doc: YamlValue) =>
            t.assert_true("scalar mapping is a mapping", doc.is_mapping())
            match doc.get("name")
                Some(v: YamlValue) =>
                    match v.as_string()
                        Some(s: String) => t.assert_eq_string("name value", s, "leonardo")
                        None => t.assert_true("name value is a string", false)
                None => t.assert_true("name key present", false)
            match doc.get("version")
                Some(v: YamlValue) => t.assert_true("version is a number", v.is_number())
                None => t.assert_true("version key present", false)
        Err(e: YamlError) => t.assert_true("scalar mapping parses: " + e.message, false)

    # ── Scalar sequence ──────────────────────────────────────────────────
    match core.yaml.parse("- a\n- b\n- c")
        Ok(doc: YamlValue) =>
            t.assert_true("scalar sequence is a sequence", doc.is_sequence())
            t.assert_eq_int("scalar sequence length", doc.len(), 3)
            match doc.at(1)
                Some(v: YamlValue) =>
                    match v.as_string()
                        Some(s: String) => t.assert_eq_string("sequence[1]", s, "b")
                        None => t.assert_true("sequence[1] is a string", false)
                None => t.assert_true("sequence[1] present", false)
        Err(e: YamlError) => t.assert_true("scalar sequence parses: " + e.message, false)

    # ── Compact mapping-in-sequence-item (the route-file shape) ─────────
    String: routes_yaml = "routes:\n  - path: /users/{id}\n    verb: GET\n    handler: get_user\n  - path: /users\n    verb: POST\n    handler: create_user\n"
    match core.yaml.parse(routes_yaml)
        Ok(doc: YamlValue) =>
            match doc.get("routes")
                Some(routes: YamlValue) =>
                    t.assert_true("routes is a sequence", routes.is_sequence())
                    t.assert_eq_int("routes length", routes.len(), 2)
                    match routes.at(0)
                        Some(r0: YamlValue) =>
                            t.assert_true("routes[0] is a mapping", r0.is_mapping())
                            match r0.get("path")
                                Some(p: YamlValue) =>
                                    match p.as_string()
                                        Some(s: String) => t.assert_eq_string("routes[0].path", s, "/users/{id}")
                                        None => t.assert_true("routes[0].path is a string", false)
                                None => t.assert_true("routes[0].path present", false)
                            match r0.get("verb")
                                Some(v: YamlValue) =>
                                    match v.as_string()
                                        Some(s: String) => t.assert_eq_string("routes[0].verb", s, "GET")
                                        None => t.assert_true("routes[0].verb is a string", false)
                                None => t.assert_true("routes[0].verb present", false)
                            match r0.get("handler")
                                Some(h: YamlValue) =>
                                    match h.as_string()
                                        Some(s: String) => t.assert_eq_string("routes[0].handler", s, "get_user")
                                        None => t.assert_true("routes[0].handler is a string", false)
                                None => t.assert_true("routes[0].handler present", false)
                        None => t.assert_true("routes[0] present", false)
                    match routes.at(1)
                        Some(r1: YamlValue) =>
                            match r1.get("verb")
                                Some(v: YamlValue) =>
                                    match v.as_string()
                                        Some(s: String) => t.assert_eq_string("routes[1].verb", s, "POST")
                                        None => t.assert_true("routes[1].verb is a string", false)
                                None => t.assert_true("routes[1].verb present", false)
                        None => t.assert_true("routes[1] present", false)
                None => t.assert_true("routes key present", false)
        Err(e: YamlError) => t.assert_true("route file parses: " + e.message, false)

    # ── Nested mapping under a mapping key with no inline value ─────────
    match core.yaml.parse("outer:\n  inner: 42\n  other: hi")
        Ok(doc: YamlValue) =>
            match doc.get("outer")
                Some(outer: YamlValue) =>
                    t.assert_true("nested outer is a mapping", outer.is_mapping())
                    match outer.get("inner")
                        Some(v: YamlValue) => t.assert_eq_int("nested inner value", v.as_number() as Int, 42)
                        None => t.assert_true("nested inner present", false)
                None => t.assert_true("outer key present", false)
        Err(e: YamlError) => t.assert_true("nested mapping parses: " + e.message, false)

    # ── Quoted strings ───────────────────────────────────────────────────
    match core.yaml.parse("a: \"hello: world # not a comment\"\nb: 'it''s quoted'")
        Ok(doc: YamlValue) =>
            match doc.get("a")
                Some(v: YamlValue) =>
                    match v.as_string()
                        Some(s: String) => t.assert_eq_string("dquoted value with colon+hash", s, "hello: world # not a comment")
                        None => t.assert_true("a value is a string", false)
                None => t.assert_true("a key present", false)
            match doc.get("b")
                Some(v: YamlValue) =>
                    match v.as_string()
                        Some(s: String) => t.assert_eq_string("squoted value with doubled quote", s, "it's quoted")
                        None => t.assert_true("b value is a string", false)
                None => t.assert_true("b key present", false)
        Err(e: YamlError) => t.assert_true("quoted strings parse: " + e.message, false)

    # ── Comments and blank lines interleaved ─────────────────────────────
    match core.yaml.parse("# a top comment\na: 1\n\n# another comment\nb: 2  # trailing comment\n")
        Ok(doc: YamlValue) =>
            match doc.get("a")
                Some(v: YamlValue) => t.assert_eq_int("a after comment", v.as_number() as Int, 1)
                None => t.assert_true("a present after comment", false)
            match doc.get("b")
                Some(v: YamlValue) => t.assert_eq_int("b with trailing comment", v.as_number() as Int, 2)
                None => t.assert_true("b present with trailing comment", false)
        Err(e: YamlError) => t.assert_true("comments/blank lines parse: " + e.message, false)

    # ── bool/null resolution, including deliberate non-resolution of yes/no ─
    match core.yaml.parse("t: true\nf: false\nn: null\ny: yes\nempty:")
        Ok(doc: YamlValue) =>
            match doc.get("t")
                Some(v: YamlValue) => t.assert_true("true resolves to bool", v.is_bool() and v.as_bool())
                None => t.assert_true("t present", false)
            match doc.get("f")
                Some(v: YamlValue) => t.assert_true("false resolves to bool", v.is_bool() and v.as_bool() == false)
                None => t.assert_true("f present", false)
            match doc.get("n")
                Some(v: YamlValue) => t.assert_true("null resolves to null", v.is_null())
                None => t.assert_true("n present", false)
            match doc.get("y")
                Some(v: YamlValue) => t.assert_true("'yes' stays a string, not a bool", v.is_string())
                None => t.assert_true("y present", false)
            match doc.get("empty")
                Some(v: YamlValue) => t.assert_true("empty inline value is null", v.is_null())
                None => t.assert_true("empty present", false)
        Err(e: YamlError) => t.assert_true("bool/null resolution parses: " + e.message, false)

    # ── Malformed input ───────────────────────────────────────────────────
    match core.yaml.parse("")
        Ok(doc: YamlValue) => t.assert_true("empty document is an error", false)
        Err(e: YamlError) => t.assert_true("empty document errors", true)

    match core.yaml.parse("a: 1\n\tb: 2")
        Ok(doc: YamlValue) => t.assert_true("tab in indentation is an error", false)
        Err(e: YamlError) => t.assert_true("tab in indentation errors", true)

    match core.yaml.parse("not a mapping or sequence at all just : : weird")
        Ok(doc: YamlValue) => t.assert_true("malformed key:value still parsed (lenient — treated as a string key)", true)
        Err(e: YamlError) => t.assert_true("malformed key:value errors (also acceptable)", true)

    t.print_summary("core.yaml (YAML-subset parser)")
    return t.failed
