# core.cast — the errors of the casts through JSON (docs/cast-table.md,
# "Casts through JSON").
#
# `x as T` between two JSON-serializable types, and `v as T` with `v` a
# `JsonValue`, evaluate to `Result(T)`. The `Err` is a `String`, like
# every fallible cast's, and here it is always one of the constants
# below, so that code tells the failures apart with a value pattern:
#
#     match v as Point
#         Ok(p: Point) => ...
#         Err(== core.cast.MISSING_FIELD) => ...
#         Err(e: String) => ...
#
# Compare against the constant, never against its text. Which field
# failed is not part of the error: a cast is all or nothing.
module core.cast

# The JSON is `null`, and the target isn't an `Option`.
public const String: NULL_VALUE = "cast: null value"

# A field of the target type is absent from the JSON object.
public const String: MISSING_FIELD = "cast: missing field"

# A value has the wrong JSON type: a string where a number is expected,
# an object where an array is expected, ...
public const String: WRONG_TYPE = "cast: wrong type"

# A number doesn't fit: an `Int` beyond 64 bits, a `Byte` above 255.
public const String: OUT_OF_RANGE = "cast: out of range"
