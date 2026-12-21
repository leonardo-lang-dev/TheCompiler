# Same minimal distroless/cc base as ../pod/Dockerfile — see that file's
# and ../pod/README.md's comments for the full rationale (no shell, no
# package manager, matches leonardo's own dynamic-link requirements).
FROM gcr.io/distroless/cc-debian12

ADD https_pod_payload.tar /

# Defaults baked in; every one overridable per container instance via
# `docker run -e PORT=... https-pod-demo` — e.g. two replicas on
# different host ports both reading these same baked-in cert/fixture
# paths, only PORT differing between them (see https_server/README.md).
ENV PORT=8443
ENV CA_PATH=/app/certs/ca.pem
ENV CERT_PATH=/app/certs/server.pem
ENV KEY_PATH=/app/certs/server.key
ENV PWA_ROOT=/app/fixture
ENV MAX_CONNS=50

# Exec-form — see ../pod/README.md's "distroless/cc has no shell" note;
# same reasoning applies here unchanged. No --pkg= for greeter/mathutils-
# style deps this time: this app has none, just the two implicit
# defaults (sdk.zip, runtime-drivers.zip) every leonardo_binary needs.
ENTRYPOINT ["/app/leonardo", "/app/https_server.zip", "examples.pwa_https_server", "--pkg=/app/sdk.zip", "--pkg=/app/runtime-drivers.zip"]
