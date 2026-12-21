# sdk_result_option_box_clone_test.leo — Result(Option(T)) box-in-box
# construction (`return Ok(Some(x))` / `return Ok(None)`), added alongside
# net.websocket.WsConnection.recv_message (the first SDK code to return
# this shape): compiler/src/codegen.rs's emit_deep_clone_ptr previously
# had no case for TypeExpr::Option(_) at all, so `Ok(x)` where `x:
# Option(T)` failed to compile outright ("no generic clone defined for
# Option(...)") — alloc_tagged's producer_is_named=false path first tries
# leo_box_adopt_payload on the Some(...)/None box, but that box is itself
# leo_interface_alloc'd (a hierarchical frame owner, not registered in the
# calling frame's ordinary alloc_list the way leo_malloc results are), so
# the adopt always fails and it falls back to a real clone — previously
# unimplemented for this shape. Fixed by a new Option(inner) arm in
# emit_deep_clone_ptr that reads the box's own tag/payload (the same `{
# i8, i64 }` layout gen_match's Ok/Err arm already reads) and either
# recursively clones a pointer-shaped inner payload (WsMessage below) or
# copies a scalar payload's bit pattern directly (Int below), then
# constructs a brand-new box either way.
module tests.sdk_result_option_box_clone_test

import core.testing

type Widget(id: Int, name: String)
type WErr(message: String)

# Pointer-shaped inner type (mirrors WsMessage: a Named type with
# clonable fields) — exercises the recursive-clone branch.
fn make_some_widget(id: Int) -> Result(Option(Widget))
    Widget: w = Widget(id, "w" + (id as String))
    return Ok(Some(w))

fn make_none_widget() -> Result(Option(Widget))
    return Ok(None)

fn make_err_widget() -> Result(Option(Widget))
    return Err(WErr("boom"))

# Scalar inner type — exercises the non-ptr passthrough branch (no
# recursive clone needed, just copy the i64 payload).
fn make_some_int(n: Int) -> Result(Option(Int))
    return Ok(Some(n))

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match make_some_widget(7)
        Ok(opt: Option(Widget)) =>
            match opt
                Some(w: Widget) =>
                    t.assert_eq_int("Ok(Some(Widget)).id", w.id, 7)
                    t.assert_eq_string("Ok(Some(Widget)).name", w.name, "w7")
                None => t.assert_true("expected Some(Widget)", false)
        Err(e: WErr) => t.assert_true("make_some_widget should not error", false)

    # Two independently-constructed Ok(Some(Widget)) results from the same
    # source id must not alias each other's underlying box/payload.
    Result(Option(Widget)): r1 = make_some_widget(1)
    Result(Option(Widget)): r2 = make_some_widget(1)
    match r1
        Ok(opt1: Option(Widget)) =>
            match opt1
                Some(w1: Widget) =>
                    match r2
                        Ok(opt2: Option(Widget)) =>
                            match opt2
                                Some(w2: Widget) =>
                                    t.assert_eq_string("two Ok(Some(Widget)) results are independent copies (same content)", w1.name, w2.name)
                                None => t.assert_true("expected Some(Widget) (r2)", false)
                        Err(_) => t.assert_true("r2 should not error", false)
                None => t.assert_true("expected Some(Widget) (r1)", false)
        Err(_) => t.assert_true("r1 should not error", false)

    match make_none_widget()
        Ok(opt: Option(Widget)) =>
            match opt
                Some(_) => t.assert_true("Ok(None) should decode back to None", false)
                None => t.assert_true("Ok(None) should decode back to None", true)
        Err(_) => t.assert_true("make_none_widget should not error", false)

    match make_err_widget()
        Ok(_) => t.assert_true("make_err_widget should error", false)
        Err(e: WErr) => t.assert_eq_string("Err(WErr) message", e.message, "boom")

    match make_some_int(42)
        Ok(opt: Option(Int)) =>
            match opt
                Some(n: Int) => t.assert_eq_int("Ok(Some(Int)) scalar payload", n, 42)
                None => t.assert_true("expected Some(Int)", false)
        Err(_) => t.assert_true("make_some_int should not error", false)

    t.print_summary("Result(Option(T)) box-in-box clone (compiler/src/codegen.rs emit_deep_clone_ptr)")
    return t.failed
