# tests/sdk_yaml_codec_test.leo — regression test for the declarative
# YAML<->interface/type codec (TypeName.deserialize_yaml/
# .deserialize_yaml_string / instance.serialize_yaml — see
# compiler/src/codegen.rs's ensure_yaml_codec_generated and docs/status.md,
# "YAML codec"). `import core.yaml` here is only for naming `YamlValue`/
# `YamlError` in match-pattern annotations and calling `core.yaml.parse`
# directly in test #1 — the three codec methods themselves need no import at
# all (core.yaml is force-bundled implicitly whenever they're used anywhere
# in the program — see main.rs's program_uses_yaml_codec).
module tests.sdk_yaml_codec_test

import core.testing
import core.yaml

type Address(city: String, zip: Int)

type Person(name: String, age: Int, active: Bool, score: Float, tag: Byte, nick: Option(String), pets: Array(String), home: Address)

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── 1. Scalar-only round trip via a YamlValue, and via a YAML string ──
    Result(YamlValue): parsed = core.yaml.parse("city: \"Rome\"\nzip: 100")
    match parsed
        Err(e: YamlError) =>
            t.assert_true("address YAML parses", false)
        Ok(y: YamlValue) =>
            Result(Address): a = Address.deserialize_yaml(y)
            match a
                Err(e2: YamlError) =>
                    t.assert_true("address decodes", false)
                Ok(addr: Address) =>
                    t.assert_eq_string("address.city", addr.city, "Rome")
                    t.assert_eq_int("address.zip", addr.zip, 100)

    Result(Address): a2 = Address.deserialize_yaml_string("city: \"Milan\"\nzip: 200")
    match a2
        Err(e3: YamlError) =>
            t.assert_true("address decodes from string", false)
        Ok(addr2: Address) =>
            t.assert_eq_string("address (from string).city", addr2.city, "Milan")
            t.assert_eq_int("address (from string).zip", addr2.zip, 200)

    # ── 2. Full type with nested Named/Array/Option/Bool/Float/Byte fields,
    # round-tripped through serialize_yaml -> deserialize_yaml_string ──────
    Array(String): pets = ["Rex", "Milo"]
    Address: home = Address("Turin", 300)
    Person: p = Person("Ada", 30, true, 2.5, 7 as Byte, Some("A"), pets, home)
    String: encoded = p.serialize_yaml()

    Result(Person): decoded = Person.deserialize_yaml_string(encoded)
    match decoded
        Err(e4: YamlError) =>
            t.assert_true("person round-trips: " + e4.message, false)
        Ok(p2: Person) =>
            t.assert_eq_string("person.name", p2.name, "Ada")
            t.assert_eq_int("person.age", p2.age, 30)
            t.assert_true("person.active", p2.active)
            t.assert_true("person.score", p2.score > 2.4 and p2.score < 2.6)
            t.assert_true("person.tag", (p2.tag as Int) == 7)
            match p2.nick
                Some(n: String) => t.assert_eq_string("person.nick", n, "A")
                None => t.assert_true("person.nick present", false)
            t.assert_eq_int("person.pets.len", p2.pets.len(), 2)
            t.assert_eq_string("person.pets[0]", p2.pets.get(0), "Rex")
            t.assert_eq_string("person.pets[1]", p2.pets.get(1), "Milo")
            t.assert_eq_string("person.home.city", p2.home.city, "Turin")
            t.assert_eq_int("person.home.zip", p2.home.zip, 300)

    # ── 3. Empty Array(T) round-trips (encodes as YAML null, decodes back
    # to a genuine zero-length array — core.yaml's own grammar has no flow-
    # style '[]', so this is the only representation available) ────────────
    Array(String): no_pets = []
    Person: p3 = Person("Bo", 5, false, 0.0, 1 as Byte, None, no_pets, Address("X", 1))
    Result(Person): decoded3 = Person.deserialize_yaml_string(p3.serialize_yaml())
    match decoded3
        Err(e5: YamlError) => t.assert_true("empty-array person round-trips", false)
        Ok(p4: Person) => t.assert_eq_int("empty pets.len after round trip", p4.pets.len(), 0)

    # ── 4. Missing field -> Err, not a silent default ──────────────────────
    Result(Address): missing = Address.deserialize_yaml_string("city: \"Rome\"")
    match missing
        Err(e6: YamlError) => t.assert_true("missing field is Err", true)
        Ok(a3: Address) => t.assert_true("missing field is Err", false)

    # ── 5. Wrong-typed field -> Err, not a silent coercion ──────────────────
    Result(Address): wrong_type = Address.deserialize_yaml_string("city: \"Rome\"\nzip: \"not a number\"")
    match wrong_type
        Err(e7: YamlError) => t.assert_true("wrong-typed field is Err", true)
        Ok(a4: Address) => t.assert_true("wrong-typed field is Err", false)

    # ── 6. Malformed YAML text -> Err (parse failure forwarded) ─────────────
    Result(Address): bad_yaml = Address.deserialize_yaml_string("")
    match bad_yaml
        Err(e8: YamlError) => t.assert_true("empty YAML text is Err", true)
        Ok(a5: Address) => t.assert_true("empty YAML text is Err", false)

    # ── 7. Option(T) field: absent key AND explicit YAML null both -> None ──
    Result(Person): no_nick = Person.deserialize_yaml_string("name: \"Bo\"\nage: 5\nactive: false\nscore: 0.0\ntag: 1\npets:\nhome:\n  city: \"X\"\n  zip: 1")
    match no_nick
        Err(e9: YamlError) => t.assert_true("absent-Option field decodes: " + e9.message, false)
        Ok(p5: Person) =>
            match p5.nick
                Some(n2: String) => t.assert_true("absent Option field is None", false)
                None => t.assert_true("absent Option field is None", true)

    Result(Person): null_nick = Person.deserialize_yaml_string("name: \"Bo\"\nage: 5\nactive: false\nscore: 0.0\ntag: 1\nnick: null\npets:\nhome:\n  city: \"X\"\n  zip: 1")
    match null_nick
        Err(e10: YamlError) => t.assert_true("null-Option field decodes: " + e10.message, false)
        Ok(p6: Person) =>
            match p6.nick
                Some(n3: String) => t.assert_true("explicit-null Option field is None", false)
                None => t.assert_true("explicit-null Option field is None", true)

    t.print_summary("YAML codec: deserialize_yaml/deserialize_yaml_string/serialize_yaml — round trip and error paths")
    return t.failed
