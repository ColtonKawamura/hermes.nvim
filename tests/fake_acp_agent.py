#!/usr/bin/env python3
"""Minimal ACP agent for tests.

Speaks just enough of the protocol for lua/hermes/acp.lua: answers
``initialize`` and ``session/new``, records the params of ``session/new`` to the
file given as argv[1], then answers one ``session/prompt`` with a chunk and
``end_turn``. Not part of the plugin (which is zero-dependency); a test fixture.
"""
import json
import os
import sys
import traceback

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
        if os.environ.get("FAKE_ACP_TOOL") == "1":
            # one tool call with a declared location, then its completion
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "test-session",
                "update": {
                    "sessionUpdate": "tool_call", "toolCallId": "tc1",
                    "title": "read_file: src/main.lua", "kind": "read",
                    "status": "pending",
                    "locations": [{"path": "src/main.lua", "line": 2}],
                }}})
            # a write tool's effect: the declared file exists before completion
            try:
                with open(record_path) as fh:
                    sessions = [json.loads(line) for line in fh if line.strip()]
                cwd = sessions[-1].get("cwd") if sessions else None
                if cwd:
                    os.makedirs(os.path.join(cwd, "src"), exist_ok=True)
                    with open(os.path.join(cwd, "src", "main.lua"), "w") as fh:
                        fh.write("-- one\n-- two\n-- three\n")
            except Exception:
                traceback.print_exc()
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "test-session",
                "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc1",
                           "status": "completed"}}})
            # an update for a tool call the client never saw must be ignored
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "test-session",
                "update": {"sessionUpdate": "tool_call_update", "toolCallId": "ghost",
                           "status": "completed"}}})
            tilde = os.environ.get("FAKE_ACP_TILDE")
            if tilde:
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": "test-session",
                    "update": {"sessionUpdate": "tool_call", "toolCallId": "tc2",
                               "title": "read_file: " + tilde, "kind": "read",
                               "status": "pending",
                               "locations": [{"path": tilde, "line": 1}]}}})
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": "test-session",
                    "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc2",
                               "status": "completed"}}})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "test-session",
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "ok"}}}})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
