# net.connection — Sendable, a structural interface conformance "trait"
# (Go-style duck typing; see docs/leonardo-spec.md's "Structural
# conformance", implemented in compiler/src/typeck.rs's
# `structurally_conforms`/`interface_is_trait` and
# compiler/src/codegen.rs's `ensure_fn_monomorphized`).
#
# A trait is a zero-field interface with at least one method: any
# concrete interface declaring a matching method set satisfies it, with
# no explicit relationship to this declaration and no shared base type.
# `net.tcp.TcpConnection` and `net.tls.TlsConnection` both already declare
# exactly `send_bytes`/`recv_bytes`/`close` with these signatures — that's
# what lets `net.http_server.write_response`/`write_response_keep_alive`
# (previously `TcpConnection`-only, with `net.https_server` carrying a
# byte-for-byte duplicate `_tls` twin of each) accept either connection
# type directly, with the compiler generating one concrete specialization
# of the calling function per connection type actually passed.
#
# A trait's own method bodies below are never executed — codegen never
# dispatches through them; every real call resolves to the CONCRETE
# conforming type's own compiled method instead (see
# `ensure_fn_monomorphized`'s doc comment). They exist only because the
# Leonardo grammar has no signature-only ("abstract") method syntax yet —
# `parse_fn_decl` unconditionally requires a full body, contradicting
# docs/leonardo-spec.md's own body-less `Foldable(T)`/`Functor(T)`
# illustration — so these bodies are unreachable placeholders, not a
# behavior callers can observe.
module net.connection

public interface Sendable
    fn send_bytes(data: Array(Byte)) -> Int
        return 0

    fn recv_bytes(n: Int) -> Array(Byte)
        return []

    fn close() -> Int
        return 0
