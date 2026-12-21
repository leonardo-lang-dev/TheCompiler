# tests/sdk_json_codec_test.leo — regression test for the declarative
# JSON<->interface/type codec (TypeName.deserialize_json/
# .deserialize_json_string / instance.serialize_json — see
# compiler/src/codegen.rs's ensure_json_codec_generated and docs/status.md,
# "JSON codec"). `import core.json` here is only for naming `JsonValue`/
# `JsonError` in match-pattern annotations and calling `core.json.parse`
# directly in test #1 — the three codec methods themselves need no import at
# all (core.json is force-bundled implicitly whenever they're used anywhere
# in the program — see main.rs's program_uses_json_codec), same convenience
# as `.serialize()`/`.deserialize()` for the binary wire codec.
module tests.sdk_json_codec_test

import core.testing
import core.json

type Address(city: String, zip: Int)

type Person(name: String, age: Int, active: Bool, score: Float, tag: Byte, nick: Option(String), pets: Array(String), home: Address)

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── 1. Scalar-only round trip via a JsonValue, and via a JSON string ──
    Result(JsonValue): parsed = core.json.parse("{\"city\": \"Rome\", \"zip\": 100}")
    match parsed
        Err(e: JsonError) =>
            t.assert_true("address JSON parses", false)
        Ok(j: JsonValue) =>
            Result(Address): a = Address.deserialize_json(j)
            match a
                Err(e2: JsonError) =>
                    t.assert_true("address decodes", false)
                Ok(addr: Address) =>
                    t.assert_eq_string("address.city", addr.city, "Rome")
                    t.assert_eq_int("address.zip", addr.zip, 100)

    Result(Address): a2 = Address.deserialize_json_string("{\"city\": \"Milan\", \"zip\": 200}")
    match a2
        Err(e3: JsonError) =>
            t.assert_true("address decodes from string", false)
        Ok(addr2: Address) =>
            t.assert_eq_string("address (from string).city", addr2.city, "Milan")
            t.assert_eq_int("address (from string).zip", addr2.zip, 200)

    # ── 2. Full type with nested Named/Array/Option/Bool/Float/Byte fields,
    # round-tripped through serialize_json -> deserialize_json_string ──────
    Array(String): pets = ["Rex", "Milo"]
    Address: home = Address("Turin", 300)
    Person: p = Person("Ada", 30, true, 2.5, 7 as Byte, Some("A"), pets, home)
    String: encoded = p.serialize_json()

    Result(Person): decoded = Person.deserialize_json_string(encoded)
    match decoded
        Err(e4: JsonError) =>
            t.assert_true("person round-trips", false)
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

    # ── 3. Missing field -> Err, not a silent default ──────────────────────
    Result(Address): missing = Address.deserialize_json_string("{\"city\": \"Rome\"}")
    match missing
        Err(e5: JsonError) => t.assert_true("missing field is Err", true)
        Ok(a3: Address) => t.assert_true("missing field is Err", false)

    # ── 4. Wrong-typed field -> Err, not a silent coercion ──────────────────
    Result(Address): wrong_type = Address.deserialize_json_string("{\"city\": \"Rome\", \"zip\": \"not a number\"}")
    match wrong_type
        Err(e6: JsonError) => t.assert_true("wrong-typed field is Err", true)
        Ok(a4: Address) => t.assert_true("wrong-typed field is Err", false)

    # ── 5. Invalid JSON text -> Err (parse failure forwarded, not a panic) ──
    Result(Address): bad_json = Address.deserialize_json_string("not json at all")
    match bad_json
        Err(e7: JsonError) => t.assert_true("invalid JSON text is Err", true)
        Ok(a5: Address) => t.assert_true("invalid JSON text is Err", false)

    # ── 6. Option(T) field: absent key AND explicit JSON null both -> None ──
    Result(Person): no_nick = Person.deserialize_json_string("{\"name\": \"Bo\", \"age\": 5, \"active\": false, \"score\": 0.0, \"tag\": 1, \"pets\": [], \"home\": {\"city\": \"X\", \"zip\": 1}}")
    match no_nick
        Err(e8: JsonError) => t.assert_true("absent-Option field decodes", false)
        Ok(p3: Person) =>
            match p3.nick
                Some(n2: String) => t.assert_true("absent Option field is None", false)
                None => t.assert_true("absent Option field is None", true)

    Result(Person): null_nick = Person.deserialize_json_string("{\"name\": \"Bo\", \"age\": 5, \"active\": false, \"score\": 0.0, \"tag\": 1, \"nick\": null, \"pets\": [], \"home\": {\"city\": \"X\", \"zip\": 1}}")
    match null_nick
        Err(e9: JsonError) => t.assert_true("null-Option field decodes", false)
        Ok(p4: Person) =>
            match p4.nick
                Some(n3: String) => t.assert_true("explicit-null Option field is None", false)
                None => t.assert_true("explicit-null Option field is None", true)

    t.print_summary("JSON codec: deserialize_json/deserialize_json_string/serialize_json — round trip and error paths")
    return t.failed
