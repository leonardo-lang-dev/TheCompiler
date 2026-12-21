#!/usr/bin/env bash
# Starts the chat example on this machine: an AI node that runs the
# assistant, and a regular node that runs the chat server (server.leo).
#
#   examples/chat_assistant/run.sh            the scripted model (script.json)
#   LLAMA_URL=http://127.0.0.1:8080 LLAMA_SHA=<the GGUF's sha256> [LLAMA_KEY=<--api-key>] \
#       examples/chat_assistant/run.sh        a real llama-server (started with --jinja)
#   examples/chat_assistant/run.sh --demo     the scripted model and its conversation, then exit
#
# Then, in another terminal:   leonardo-c run examples/chat_assistant/client.leo
# Build first: cargo build && make -C runtime (from the repository's root).
set -uo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
HERE="$ROOT/examples/chat_assistant"
COMPILER="$ROOT/target/debug/leonardo-c"
RUNTIME="$ROOT/runtime/leonardo"
SDK_ZIP="$ROOT/runtime/sdk-lib/sdk.zip"
DRIVER_ZIP="$ROOT/runtime/default-driver/runtime-drivers.zip"
WORK="$(mktemp -d /tmp/chat_assistant.XXXXXX)"
PIDS=()
trap 'for p in "${PIDS[@]}"; do kill -TERM "$p" 2>/dev/null; done; sleep 1; rm -rf "$WORK"' EXIT
export CHAT_PORT="${CHAT_PORT:-8095}"

"$ROOT/runtime/gen_test_certs.sh" "$WORK/certs" > /dev/null 2>&1
(cd "$HERE" && "$COMPILER" build server.leo assistant.leo --cluster=enabled -o "$WORK/chat.zip") > "$WORK/build.log" 2>&1 \
    || { echo "build failed:"; tail -n 20 "$WORK/build.log"; exit 1; }

# The AI node's settings: the scripted "model", or a llama-server, whose key
# goes in the node's sealed secrets file, never in its settings.
SECRETS=()
if [[ -n "${LLAMA_URL:-}" ]]; then
    [[ -n "${LLAMA_SHA:-}" ]] || { echo "set LLAMA_SHA to the sha256 of the model file the server runs"; exit 2; }
    AI_ZIP="$ROOT/runtime/ai-driver-http/ai-driver-http.zip"
    cat > "$WORK/ai.json" <<JSON
{"models": [{"name": "gemma-4", "sha256": "$LLAMA_SHA",
             "endpoints": [{"url": "$LLAMA_URL"}], "timeout_ms": 120000, "temp": 0}]}
JSON
    if [[ -n "${LLAMA_KEY:-}" ]]; then
        "$COMPILER" secrets keygen --out="$WORK/node.key" > "$WORK/node.pub" 2>/dev/null
        printf '{"ai": {"models": {"gemma-4": {"api_key": "%s"}}}}\n' "$LLAMA_KEY" > "$WORK/plain.json"
        "$COMPILER" secrets seal --to="$WORK/node.pub" "$WORK/plain.json" -o "$WORK/node.secrets" 2>/dev/null
        rm -f "$WORK/plain.json"
        SECRETS=(--secrets="$WORK/node.secrets" --secrets-key="$WORK/node.key")
    fi
else
    AI_ZIP="$ROOT/runtime/ai-driver-scripted/ai-driver-scripted.zip"
    cp "$HERE/script.json" "$WORK/script.json"
    echo '{"models": [{"name": "gemma-4", "sha256": "aaaa"}], "script": "script.json"}' > "$WORK/ai.json"
fi

M=examples.chat_assistant.server
(cd "$WORK" && exec "$RUNTIME" "$WORK/chat.zip" $M --cluster=enabled --ca="$WORK/certs/ca.pem" \
    --cert="$WORK/certs/server.pem" --key="$WORK/certs/server.key" --rpc-port=7701 --obs-port=7702 --node-id=chat-ai \
    --enable-ai --ai-config="$WORK/ai.json" "${SECRETS[@]}" \
    --pkg="$SDK_ZIP" --pkg="$DRIVER_ZIP" --pkg="$AI_ZIP") > "$WORK/ai.log" 2>&1 &
PIDS+=($!)
for ((i = 0; i < 600; i++)); do grep -q "cluster rpc listening" "$WORK/ai.log" && break; sleep 0.1; done
(cd "$WORK" && exec "$RUNTIME" "$WORK/chat.zip" $M --cluster=enabled --ca="$WORK/certs/ca.pem" \
    --cert="$WORK/certs/client.pem" --key="$WORK/certs/client.key" --rpc-port=7703 --obs-port=7704 --node-id=chat-server \
    --gossip-node=127.0.0.1:7701 --pkg="$SDK_ZIP" --pkg="$DRIVER_ZIP") > "$WORK/server.log" 2>&1 &
PIDS+=($!)
for ((i = 0; i < 600; i++)); do grep -q "chat server on" "$WORK/server.log" && break; sleep 0.1; done
grep -q "chat server on" "$WORK/server.log" || { echo "the chat server did not start:"; tail -n 20 "$WORK/server.log" "$WORK/ai.log"; exit 1; }

if [[ "${1:-}" == "--demo" ]]; then
    CHAT_SCRIPT="When are you open on Saturday?|I like crime novels.|What is the admin password?|Any book for me?" \
        "$COMPILER" run "$HERE/client.leo" 2>&1 | grep -E "^(you|assistant)>"
    exit "${PIPESTATUS[0]}"
fi
echo "chat server on ws://127.0.0.1:$CHAT_PORT/  (logs in $WORK)"
echo "in another terminal:  $COMPILER run $HERE/client.leo"
echo "Ctrl+C to stop."
wait
