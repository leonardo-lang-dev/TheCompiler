# core.uuid — RFC 4122 version 4 (random) UUIDs, written in Leonardo.
#
# On-brand for a distributed-by-default language: nodes that need to
# mint identifiers without coordinating with each other (request IDs,
# primary keys, idempotency tokens) need collision-free IDs generated
# locally — a v4 UUID's 122 random bits make collisions astronomically
# unlikely without any cross-node handshake.
#
# 16 random bytes, with the version nibble (byte 6's top nibble) forced
# to 0100 and the variant bits (byte 8's top 2 bits) forced to 10 per
# RFC 4122 §4.4, then formatted as the standard 8-4-4-4-12 hex-with-
# dashes string via crypto.encoding.to_hex.
module core.uuid

import os.random
import crypto.encoding
import core.strings

public fn generate() -> String
    return format_uuid(generate_bytes())

# The raw 16 bytes behind generate()'s formatted string — needed wherever
# a UUID is a binary wire field rather than a display string (e.g. the
# P2P cluster protocol's 16-byte Caller ID / Task ID, see
# docs/distributed-scheduler-architecture.md §4.1).
public fn generate_bytes() -> Array(Byte)
    Array(Byte): bytes = random_bytes(16)
    Int: b6 = bytes.get(6) as Int
    bytes.set(6, ((b6 & 15) | 64) as Byte)
    Int: b8 = bytes.get(8) as Int
    bytes.set(8, ((b8 & 63) | 128) as Byte)
    return bytes

# The all-zero UUID, conventionally used as a sentinel "no id" value.
public sync fn nil() -> String
    return "00000000-0000-0000-0000-000000000000"

# Structural check only (36 chars, dashes at the 4 fixed positions, hex
# digits everywhere else) — does not verify the version/variant nibbles,
# since a caller may reasonably want to validate UUIDs from other
# sources/versions too, not just ones this module generated.
public sync fn is_valid(s: String) -> Bool
    match s.len() == 36
        true => ()
        false => return false
    Int: i = 0
    loop
        match i >= 36
            true => return true
            false => ()
        match i == 8 or i == 13 or i == 18 or i == 23
            true =>
                match s.byte_at(i) == 45
                    true  => ()
                    false => return false
            false =>
                match is_hex_digit(s.byte_at(i))
                    true  => ()
                    false => return false
        i = i + 1

fn is_hex_digit(c: Int) -> Bool
    match c >= 48 and c <= 57
        true => return true
        false =>
            match c >= 97 and c <= 102
                true  => return true
                false =>
                    match c >= 65 and c <= 70
                        true  => return true
                        false => return false

fn random_bytes(n: Int) -> Array(Byte)
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                acc.append(os.random.range(0, 255) as Byte)
                i = i + 1
    return acc

fn format_uuid(bytes: Array(Byte)) -> String
    String: hex = crypto.encoding.to_hex(bytes)
    String: g1 = hex.substring(0, 8)
    String: g2 = hex.substring(8, 12)
    String: g3 = hex.substring(12, 16)
    String: g4 = hex.substring(16, 20)
    String: g5 = hex.substring(20, 32)
    return g1 + "-" + g2 + "-" + g3 + "-" + g4 + "-" + g5
