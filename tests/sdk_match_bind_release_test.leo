# sdk_match_bind_release_test.leo — a match-bound payload (`Some(v: T) =>
# ...`) is freed the instant its arm is done binding it IF the arm never
# references it, instead of staying frame-owned until the enclosing
# function returns (gen_option_match, codegen.rs).
#
# `v` is a genuinely user-declared binding (the user wrote it in the
# pattern), so per the ownership contract it belongs in the frame box like
# any other named variable (docs/ownership.md §8: "your binding takes
# ownership of it in the current frame") — a USED binding is completely
# unaffected by this fix and keeps living exactly as documented. Only a
# PROVABLY UNUSED binding (never referenced anywhere in its own arm) is
# freed early, which is invisible to any observable behavior: nothing
# could ever have read it later anyway.
#
# Found via the same real O(n²) blowup as sdk_string_temp_release_test.leo:
# `match cur.read() { Some(v: String) => count = count + 1 }` in an
# n-iteration loop left n never-freed `v`s sitting in the frame.
#
# A code review after this fix first shipped (Option shape only) found it
# had NOT been propagated to gen_result_match's Ok/Err arms or to
# gen_closed_variant_match's (a `do`-block's exit-value match) Ok/Err/Some
# arms — those generators share byte-for-byte the same bound-payload
# pattern and had the identical bug left in place. release_unused_match_
# binding (the shared helper the fix was refactored into) closes all of
# them; this file's Result-/`do`-block-shaped functions below pin each one
# down at the runtime-correctness level, alongside gen_option_match's own
# Rust IR-assertion unit tests (match_bind_result_*/match_bind_closed_
# variant_* in codegen.rs).

module tests.sdk_match_bind_release_test

import core.testing

sync fn make_opt(s: String) -> Option(String)
    return Some(s)

fn count_only(s: String) -> Int
    match make_opt(s)
        Some(v: String) =>
            return 1
        None =>
            return 0

fn echo_back(s: String) -> String
    match make_opt(s)
        Some(v: String) =>
            return v
        None =>
            return "none"

# ── Result(T) shape: gen_result_match's Ok/Err arms ──────────────────────

sync fn make_res_ok(s: String) -> Result(String)
    return Ok(s)

sync fn make_res_err(s: String) -> Result(String)
    return Err(s)

fn res_count_ok(s: String) -> Int
    match make_res_ok(s)
        Ok(v: String) => return 1
        Err(e: String) => return 0

fn res_echo_ok(s: String) -> String
    match make_res_ok(s)
        Ok(v: String) => return v
        Err(e: String) => return "none"

fn res_count_err(s: String) -> Int
    match make_res_err(s)
        Ok(v: String) => return 1
        Err(e: String) => return 0

fn res_echo_err(s: String) -> String
    match make_res_err(s)
        Ok(v: String) => return "none"
        Err(e: String) => return e

# ── Closed-variant (`do`-block) shape: gen_closed_variant_match's
# Result-shaped Ok/Err and Option-shaped Some arms. Syntax mirrors
# tests/sdk_do_block_test.leo's `result_or_none`/`result_or_err`. ────────

fn cv_count_ok(cond: Bool, s: String) -> Int
    do worker
        match cond
            true => return Ok(s)
            false => return Err(s)
    match worker.await()
        Ok(v: String) => return 1
        Err(e: String) => return 0

fn cv_echo_ok(cond: Bool, s: String) -> String
    do worker
        match cond
            true => return Ok(s)
            false => return Err(s)
    match worker.await()
        Ok(v: String) => return v
        Err(e: String) => return e

fn cv_count_some(cond: Bool, s: String) -> Int
    do worker
        match cond
            true => return Some(s)
            false => return None
    match worker.await()
        Some(v: String) => return 1
        None => return 0

fn cv_echo_some(cond: Bool, s: String) -> String
    do worker
        match cond
            true => return Some(s)
            false => return None
    match worker.await()
        Some(v: String) => return v
        None => return "none"

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Unused binding: correctness of the REST of the function is
    # unaffected by freeing `v` early — the count comes from the match's
    # own control flow, never from `v` itself. ──────────────────────────
    t.assert_eq_int("unused binding: Some arm still reached correctly", count_only("anything"), 1)

    # ── Used binding: the returned value must be exactly what was passed
    # in — proves the early-release optimization (for the UNUSED case
    # above) never accidentally fires here and corrupts the value the
    # arm actually needs. ────────────────────────────────────────────────
    t.assert_eq_string("used binding: returned value is correct", echo_back("hello-world"), "hello-world")

    # ── Repeated in a loop, both shapes: proves no cross-iteration
    # corruption from freeing unused bindings eagerly, and that used
    # bindings keep returning fresh, correct, independent values every
    # iteration (not aliasing a previous iteration's freed one). ────────
    Int: i = 0
    Bool: all_correct = true
    loop
        match i >= 3000
            true => break
            false => ()
        String: payload = "item-" + (i as String)
        Int: c = count_only(payload)
        String: echoed = echo_back(payload)
        match c == 1 and echoed == payload
            false =>
                all_correct = false
            true => ()
        i = i + 1
    t.assert_true("3000 repeated calls (unused + used bindings) all compute correctly", all_correct)

    # ── Result(T) shape: same unused/used pair, both Ok and Err sides. ───
    t.assert_eq_int("Result: unused Ok binding still computes correctly", res_count_ok("anything"), 1)
    t.assert_eq_string("Result: used Ok binding returns correct value", res_echo_ok("hello-ok"), "hello-ok")
    t.assert_eq_int("Result: unused Err binding still computes correctly", res_count_err("anything"), 0)
    t.assert_eq_string("Result: used Err binding returns correct value", res_echo_err("hello-err"), "hello-err")

    Int: j = 0
    Bool: res_all_correct = true
    loop
        match j >= 1000
            true => break
            false => ()
        String: payload = "res-item-" + (j as String)
        Bool: ok_pass = res_count_ok(payload) == 1 and res_echo_ok(payload) == payload
        Bool: err_pass = res_count_err(payload) == 0 and res_echo_err(payload) == payload
        match ok_pass and err_pass
            false =>
                res_all_correct = false
            true => ()
        j = j + 1
    t.assert_true("1000 repeated Result calls (unused + used, Ok + Err) all compute correctly", res_all_correct)

    # ── Closed-variant (`do`-block) shape: same pair for the Result-shaped
    # and Option-shaped families of gen_closed_variant_match. Fewer
    # iterations than the plain-match loops above — each call submits real
    # scheduler work via the `do` block, not just a plain function call. ──
    t.assert_eq_int("do-block ClosedVariant: unused Ok binding still computes correctly", cv_count_ok(true, "anything"), 1)
    t.assert_eq_string("do-block ClosedVariant: used Ok binding returns correct value", cv_echo_ok(true, "cv-hello-ok"), "cv-hello-ok")
    t.assert_eq_int("do-block ClosedVariant: unused Err binding still computes correctly", cv_count_ok(false, "anything"), 0)
    t.assert_eq_string("do-block ClosedVariant: used Err binding returns correct value", cv_echo_ok(false, "cv-hello-err"), "cv-hello-err")
    t.assert_eq_int("do-block ClosedVariant: unused Some binding still computes correctly", cv_count_some(true, "anything"), 1)
    t.assert_eq_string("do-block ClosedVariant: used Some binding returns correct value", cv_echo_some(true, "cv-hello-some"), "cv-hello-some")
    t.assert_eq_int("do-block ClosedVariant: None side still computes correctly", cv_count_some(false, "anything"), 0)

    Int: k = 0
    Bool: cv_all_correct = true
    loop
        match k >= 100
            true => break
            false => ()
        String: payload = "cv-item-" + (k as String)
        Bool: ok_pass = cv_count_ok(true, payload) == 1 and cv_echo_ok(true, payload) == payload
        Bool: err_pass = cv_count_ok(false, payload) == 0 and cv_echo_ok(false, payload) == payload
        Bool: some_pass = cv_count_some(true, payload) == 1 and cv_echo_some(true, payload) == payload
        match ok_pass and err_pass and some_pass
            false =>
                cv_all_correct = false
            true => ()
        k = k + 1
    t.assert_true("100 repeated do-block ClosedVariant calls (unused + used, Ok + Err + Some) all compute correctly", cv_all_correct)

    t.print_summary("Match-bound payload freed on unused binding (frame-box scope fix, all match-arm shapes)")
    return t.failed
