#!/usr/bin/env python3
"""Minimal ACP agent for tests.

Speaks just enough of the protocol for lua/hermes/acp.lua: answers
``initialize``, ``session/new``, ``session/list``, ``session/load``,
``session/set_model`` and ``session/prompt``. It records the params of
``session/new`` to argv[1] (one line per call), of ``session/set_model`` to
argv[2] when given, and every session call ({method, params}) to argv[3] when
given. Not part of the plugin (which is zero-dependency); a test fixture.

Env:
  FAKE_ACP_LIST_FILE  JSON file of sessions ``session/list`` returns (array of
                      {sessionId, cwd, title, updatedAt}); re-read on every call
                      so a test can change it. Pages of 50, cursor = last id.
  FAKE_ACP_TOOL=1     a prompt emits a tool call with a declared location
  FAKE_ACP_THINKING=1 a prompt emits the model's thinking as interim message text
                      before a tool call (first prompt), before a second message
                      with another messageId (second prompt), with no leading
                      newline at all (third prompt), or ending in a newline
                      (fourth prompt); a replayed session gets a thinking
                      message before its tool call. The turn's last message is
                      the answer ("ok" is not sent).
  FAKE_ACP_STALE=1    a prompt also emits a chunk for a session id that is not
                      the active one (a client that does not filter shows it)
  FAKE_ACP_ECHO=1     a prompt also emits a user_message_chunk for the active
                      session (an agent that echoes the user's turn back)
  FAKE_ACP_FAIL_NEW_FILE  flag file path: while it exists the next session/new
                      answers with an error and the file is removed
  FAKE_ACP_COMMANDS=1 advertise slash commands right after the session/new and
                      session/load replies, and answer "/title <name>"; the
                      name "stall" is answered only once the next prompt arrives,
                      and "die" (as a name or a whole prompt) ends the process
"""
import json
import os
import sys
import traceback

record_path = sys.argv[1]
switches_path = sys.argv[2] if len(sys.argv) > 2 else None
calls_path = sys.argv[3] if len(sys.argv) > 3 else None

PAGE_SIZE = 50
current_session_id = "test-session"
session_count = 0
prompt_count = 0
stalled = None  # the id of a prompt left unanswered


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def record_call(method, params):
    if calls_path:
        with open(calls_path, "a") as fh:
            fh.write(json.dumps({"method": method, "params": params}) + "\n")


def models():
    return {
        "availableModels": [
            {"modelId": "test:alpha", "name": "Test · alpha", "description": "Provider: Test"},
            {"modelId": "test:beta", "name": "Test · beta", "description": "Provider: Test"},
        ],
        "currentModelId": "test:alpha",
    }


def stored_sessions():
    path = os.environ.get("FAKE_ACP_LIST_FILE")
    if not path:
        return []
    try:
        with open(path) as fh:
            data = json.load(fh)
        return data if isinstance(data, list) else []
    except Exception:
        return []


def update(session_id, payload):
    send({"jsonrpc": "2.0", "method": "session/update",
          "params": {"sessionId": session_id, "update": payload}})


def advertise_commands(session_id):
    """What an agent sends straight after a session/new or session/load reply."""
    if os.environ.get("FAKE_ACP_COMMANDS") != "1":
        return
    hints = {"model": "model name to switch to", "title": "new title",
             "steer": "guidance", "queue": "prompt", "undo": "number of turns"}
    names = ("help", "model", "status", "reset", "compress", "steer", "queue", "title", "undo")
    update(session_id, {"sessionUpdate": "available_commands_update", "availableCommands": [
        {"name": n, "description": "Agent " + n,
         "input": {"hint": hints[n]} if n in hints else None} for n in names]})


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
        fail_file = os.environ.get("FAKE_ACP_FAIL_NEW_FILE")
        if fail_file and os.path.exists(fail_file):
            try:
                os.remove(fail_file)
            except OSError:
                pass
            record_call("session/new", msg.get("params", {}))
            send({"jsonrpc": "2.0", "id": mid,
                  "error": {"code": -32000, "message": "session/new failed: boom"}})
        else:
            # one line per session/new, so a test can count sessions
            session_count += 1
            current_session_id = "test-session" if session_count == 1 else "test-session-%d" % session_count
            with open(record_path, "a") as fh:
                fh.write(json.dumps(msg.get("params", {})) + "\n")
            record_call("session/new", msg.get("params", {}))
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "sessionId": current_session_id,
                "models": models(),
            }})
            advertise_commands(current_session_id)

    elif method == "session/list":
        params = msg.get("params") or {}
        record_call("session/list", params)
        sessions = stored_sessions()
        cwd = params.get("cwd")
        if cwd:
            sessions = [s for s in sessions if s.get("cwd") == cwd]
        cursor = params.get("cursor")
        if cursor:
            for idx, s in enumerate(sessions):
                if s.get("sessionId") == cursor:
                    sessions = sessions[idx + 1:]
                    break
            else:
                sessions = []
        page = sessions[:PAGE_SIZE]
        next_cursor = page[-1]["sessionId"] if len(sessions) > PAGE_SIZE and page else None
        send({"jsonrpc": "2.0", "id": mid,
              "result": {"sessions": page, "nextCursor": next_cursor}})

    elif method == "session/load":
        params = msg.get("params") or {}
        record_call("session/load", params)
        sid = params.get("sessionId") or ""
        if not sid or sid == "bad-session":
            send({"jsonrpc": "2.0", "id": mid,
                  "error": {"code": -32603, "message": "Internal error",
                            "data": {"details": "not_found"}}})
        else:
            current_session_id = sid
            # the real server streams the replayed transcript BEFORE the reply
            update(sid, {"sessionUpdate": "user_message_chunk",
                         "content": {"type": "text", "text": "Question from history for " + sid}})
            if os.environ.get("FAKE_ACP_THINKING") == "1":
                # replayed chunks carry no messageId: only the order says the
                # text before a tool call was thinking
                update(sid, {"sessionUpdate": "agent_message_chunk",
                             "content": {"type": "text", "text": "Thinking from history for " + sid}})
            update(sid, {"sessionUpdate": "tool_call", "toolCallId": "hist-tc1",
                         "title": "read_file: src/main.lua", "kind": "read",
                         "status": "completed"})
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "Answer from history for " + sid}})
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "models": models(),
                "modes": {"currentModeId": "default"},
                "configOptions": [],
            }})
            advertise_commands(sid)

    elif method == "session/set_model":
        # optional argv[2]: one line per switch, so a test can assert it
        if switches_path:
            with open(switches_path, "a") as fh:
                fh.write(json.dumps(msg.get("params", {})) + "\n")
        record_call("session/set_model", msg.get("params", {}))
        send({"jsonrpc": "2.0", "id": mid, "result": {}})

    elif method == "session/prompt":
        record_call("session/prompt", msg.get("params", {}))
        sid = current_session_id
        sent = "".join(p.get("text", "") for p in (msg.get("params") or {}).get("prompt") or [])
        if stalled is not None:  # the late answer, while another turn runs
            send({"jsonrpc": "2.0", "id": stalled, "result": {"stopReason": "cancelled"}})
            stalled = None
        if os.environ.get("FAKE_ACP_COMMANDS") == "1" and sent in ("die", "/title die"):
            sys.exit(3)
        if os.environ.get("FAKE_ACP_COMMANDS") == "1" and sent == "/title stall":
            stalled = mid
            continue
        if os.environ.get("FAKE_ACP_COMMANDS") == "1" and sent.startswith("/title "):
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "Title set: " + sent[7:]}})
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
            continue
        if os.environ.get("FAKE_ACP_STALE") == "1":
            # an update for a session this pane is not showing: must be ignored
            update("stale-session", {"sessionUpdate": "agent_message_chunk",
                                     "content": {"type": "text", "text": "STALE "}})
        if os.environ.get("FAKE_ACP_ECHO") == "1":
            # an agent that echoes the user's turn back as a user_message_chunk
            prompt = (msg.get("params") or {}).get("prompt") or []
            echo = "".join(p.get("text", "") for p in prompt if isinstance(p, dict))
            update(sid, {"sessionUpdate": "user_message_chunk",
                         "content": {"type": "text", "text": echo}})
        if os.environ.get("FAKE_ACP_TOOL") == "1":
            # one tool call with a declared location, then its completion
            update(sid, {"sessionUpdate": "tool_call", "toolCallId": "tc1",
                         "title": "read_file: src/main.lua", "kind": "read",
                         "status": "pending",
                         "locations": [{"path": "src/main.lua", "line": 2}]})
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
            update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "tc1",
                         "status": "completed"})
            # an update for a tool call the client never saw must be ignored
            update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "ghost",
                         "status": "completed"})
            tilde = os.environ.get("FAKE_ACP_TILDE")
            if tilde:
                update(sid, {"sessionUpdate": "tool_call", "toolCallId": "tc2",
                             "title": "read_file: " + tilde, "kind": "read",
                             "status": "pending",
                             "locations": [{"path": tilde, "line": 1}]})
                update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "tc2",
                             "status": "completed"})
        if os.environ.get("FAKE_ACP_THINKING") == "1":
            prompt_count += 1
            if prompt_count == 1:
                # interim text before a tool call: it was thinking, not the answer
                update(sid, {"sessionUpdate": "agent_message_chunk", "messageId": "m-think-1",
                             "content": {"type": "text", "text": "\n\nLet me read the file first."}})
                update(sid, {"sessionUpdate": "tool_call", "toolCallId": "tc1",
                             "title": "read_file: src/main.lua", "kind": "read", "status": "pending"})
                update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "tc1",
                             "status": "completed"})
                answer = "\n\nThe answer is 42."
            elif prompt_count == 2:
                # interim text followed by another messageId, no tool call between
                update(sid, {"sessionUpdate": "agent_message_chunk", "messageId": "m-think-2",
                             "content": {"type": "text", "text": "\n\nOne more look first."}})
                answer = "\n\nSecond answer."
            elif prompt_count == 3:
                # two messages with NO leading newline: the pane has to break the
                # row itself or the answer would share the thinking's row
                update(sid, {"sessionUpdate": "agent_message_chunk", "messageId": "m-think-3",
                             "content": {"type": "text", "text": "Tight thinking."}})
                answer = "Tight answer."
            else:
                # thinking text that ENDS with a newline: its trailing blank row is
                # marked too, and the answer must not open on it
                update(sid, {"sessionUpdate": "agent_message_chunk", "messageId": "m-think-4",
                             "content": {"type": "text", "text": "Trailing thinking.\n"}})
                answer = "After newline."
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "messageId": "m-answer-%d" % prompt_count,
                         "content": {"type": "text", "text": answer}})
        else:
            update(sid, {"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "ok"}})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})

    elif method == "session/cancel":
        record_call("session/cancel", msg.get("params", {}))

    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
