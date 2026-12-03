#!/usr/bin/env python3
"""Minimal ACP agent for tests.

Speaks just enough of the protocol for lua/hermes/acp.lua: answers
``initialize`` and ``session/new``, records the params of ``session/new`` to the
file given as argv[1], then answers one ``session/prompt`` with a chunk and
``end_turn``. Not part of the plugin (which is zero-dependency); a test fixture.
"""
import json
import sys

record_path = sys.argv[1]


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


for raw in sys.stdin:
    raw = raw.strip()
    if not raw:
        continue
    msg = json.loads(raw)
    method = msg.get("method")
    mid = msg.get("id")

    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid,
              "result": {"protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        # one line per session/new, so a test can count sessions
        with open(record_path, "a") as fh:
            fh.write(json.dumps(msg.get("params", {})) + "\n")
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "sessionId": "test-session",
            "models": {
                "availableModels": [
                    {"modelId": "test:alpha", "name": "Test · alpha", "description": "Provider: Test"},
                    {"modelId": "test:beta", "name": "Test · beta", "description": "Provider: Test"},
                ],
                "currentModelId": "test:alpha",
            },
        }})
    elif method == "session/set_model":
        # optional argv[2]: one line per switch, so a test can assert it
        if len(sys.argv) > 2:
            with open(sys.argv[2], "a") as fh:
                fh.write(json.dumps(msg.get("params", {})) + "\n")
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "test-session",
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "ok"}}}})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
