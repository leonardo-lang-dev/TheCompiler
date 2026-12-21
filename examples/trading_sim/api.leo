# examples/trading_sim/api.leo — REST handlers for the trading-sim demo,
# dispatched by routes declared in examples/trading_sim/routes.yaml (same
# net.rest YAML-router pattern examples/rest_server.leo already
# established). Deliberately its own module/file, separate from
# examples/trading_sim/book.leo's order-book logic, examples/trading_sim/
# engine.leo's single-writer serialization, and examples/trading_sim/
# main.leo's accept loop — see book.leo's own header comment for why this
# demo is split across files at all, and engine.leo's own header comment
# for why every WRITE (submit/cancel) below goes through
# engine.submit_via_engine/cancel_via_engine rather than calling
# book.submit_limit/book.cancel directly — that indirection is the actual
# fix for the lost-update race runtime/loadtest_trading_sim.py measured.
# Reads (get_book/get_trades/get_order) stay direct book.* calls: nothing
# about the race applies to a pure read.
module examples.trading_sim.api

import net.rest
import core.json
import examples.trading_sim.book as book
import examples.trading_sim.engine as engine

type ErrorResponse(error: String)
type StatusResponse(status: String)
type TradesResponse(trades: Array(Trade))

fn handle_health(params: Array(PathParam), body: JsonValue) -> RestResponse
    return RestResponse(200, StatusResponse("ok").serialize_json())

fn handle_get_book(params: Array(PathParam), body: JsonValue) -> RestResponse
    return RestResponse(200, book.book_json(10))

fn handle_get_trades(params: Array(PathParam), body: JsonValue) -> RestResponse
    return RestResponse(200, TradesResponse(book.recent_trades(20)).serialize_json())

fn handle_get_order(params: Array(PathParam), body: JsonValue) -> RestResponse
    match net.rest.path_param(params, "id")
        None => return RestResponse(400, ErrorResponse("missing id").serialize_json())
        Some(id_str: String) =>
            match id_str as Int
                Err(bad: String) => return RestResponse(400, ErrorResponse("invalid id").serialize_json())
                Ok(id: Int) =>
                    match book.has_order(id)
                        true  => return RestResponse(200, book.order_status_json(id))
                        false => return RestResponse(404, ErrorResponse("order not found").serialize_json())

fn handle_cancel_order(params: Array(PathParam), body: JsonValue) -> RestResponse
    match net.rest.path_param(params, "id")
        None => return RestResponse(400, ErrorResponse("missing id").serialize_json())
        Some(id_str: String) =>
            match id_str as Int
                Err(bad: String) => return RestResponse(400, ErrorResponse("invalid id").serialize_json())
                Ok(id: Int) =>
                    match engine.cancel_via_engine(id)
                        Err(e: EngineError) => return RestResponse(502, ErrorResponse(e.message).serialize_json())
                        Ok(resp: String) =>
                            match resp == "{\"cancelled\":true}"
                                true  => return RestResponse(200, resp)
                                false => return RestResponse(404, ErrorResponse("order not found").serialize_json())

type SubmitOrderRequest(side: String, price_cents: Int, qty: Int, owner: Option(String))

# POST /orders — {"side":"buy"|"sell","price_cents":N,"qty":N,"owner":"..."}
# ("owner" optional, defaults to "anonymous"). Field presence/type is
# checked by SubmitOrderRequest.deserialize_json below (the compiler's
# declarative JSON codec — docs/status.md, "JSON codec"); only the
# VALUE-level business rules (side is buy/sell, price/qty positive) that
# no type declaration can express stay as explicit checks here. Validated
# request is then handed to engine.submit_via_engine — see engine.leo's
# own header comment for why that's a loopback TCP round-trip to a
# single-writer internal service rather than a direct call into
# book.submit_limit.
fn handle_submit_order(params: Array(PathParam), body: JsonValue) -> RestResponse
    match SubmitOrderRequest.deserialize_json(body)
        Err(e: JsonError) => return RestResponse(400, ErrorResponse(e.message).serialize_json())
        Ok(req: SubmitOrderRequest) =>
            match req.side == "buy" or req.side == "sell"
                false => return RestResponse(400, ErrorResponse("'side' must be 'buy' or 'sell'").serialize_json())
                true =>
                    match req.price_cents > 0
                        false => return RestResponse(400, ErrorResponse("'price_cents' must be positive").serialize_json())
                        true =>
                            match req.qty > 0
                                false => return RestResponse(400, ErrorResponse("'qty' must be positive").serialize_json())
                                true =>
                                    String: owner = req.owner otherwise "anonymous"
                                    match engine.submit_via_engine(req.side, req.price_cents, req.qty, owner)
                                        Err(e2: EngineError) => return RestResponse(502, ErrorResponse(e2.message).serialize_json())
                                        Ok(resp: String)     => return RestResponse(201, resp)

# The small, explicit, compiler-checked dispatcher net.rest's own header
# comment documents as the pattern to write (see examples/rest_server.leo)
# — net.rest itself never calls a handler directly, only matches a route
# to its `handler_key`.
public fn dispatch(handler_key: String, params: Array(PathParam), body: JsonValue) -> RestResponse
    match handler_key
        "health"        => return handle_health(params, body)
        "get_book"      => return handle_get_book(params, body)
        "get_trades"    => return handle_get_trades(params, body)
        "get_order"     => return handle_get_order(params, body)
        "cancel_order"  => return handle_cancel_order(params, body)
        "submit_order"  => return handle_submit_order(params, body)
        _               => return RestResponse(500, ErrorResponse("no handler for '" + handler_key + "'").serialize_json())
