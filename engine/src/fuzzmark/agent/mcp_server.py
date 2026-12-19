"""Model Context Protocol server over stdio, exposing the agent toolset.

Implements the tools subset of MCP directly on the standard library:
newline-delimited JSON-RPC 2.0 on stdin/stdout, with `initialize`, `ping`,
`tools/list`, and `tools/call`. Notifications are accepted and ignored.
Nothing but protocol messages may be written to stdout; diagnostics go to
stderr through `logging`.
"""

from __future__ import annotations

import json
import logging
from typing import IO, Any, Optional

from .. import __version__
from .client import EngineError
from .tools import Content, ToolError, Toolset


log = logging.getLogger(__name__)


SUPPORTED_PROTOCOL_VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603

INSTRUCTIONS = (
    "Fuzzmark is a scan-first QA tool: it finds a site's pages and form fields, "
    "suggests fuzzing values per field, and runs tests that fill forms and compare "
    "screenshots against approved baselines. Start with open_project, then "
    "list_tests. run_test returns a verdict per capture; use view_capture to look "
    "at the capture, baseline, or diff before describing a change. Use "
    "extract_fields and extract_ctas for selectors rather than guessing them. To "
    "test a path through the site, walk it with start_walk and walk_step, capturing "
    "each page, and save the journey close_walk returns. Jobs "
    "you start run on the same engine as the Fuzzmark desktop app when it is open, "
    "so the user can watch them there."
)


class McpServer:
    def __init__(self, toolset: Toolset) -> None:
        self.toolset = toolset

    def serve(self, instream: IO[str], outstream: IO[str]) -> None:
        """Read one JSON-RPC message per line until EOF, writing one response per request."""
        for line in instream:
            line = line.strip()
            if not line:
                continue
            response = self.handle_line(line)
            if response is not None:
                outstream.write(json.dumps(response, ensure_ascii=False, separators=(",", ":")))
                outstream.write("\n")
                outstream.flush()

    def handle_line(self, line: str) -> Optional[Any]:
        try:
            message = json.loads(line)
        except json.JSONDecodeError as exc:
            return _error(None, PARSE_ERROR, f"parse error: {exc}")
        if isinstance(message, list):
            replies = [r for r in (self.handle(m) for m in message) if r is not None]
            return replies or None
        return self.handle(message)

    def handle(self, message: Any) -> Optional[dict]:
        if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
            return _error(_id_of(message), INVALID_REQUEST, "invalid JSON-RPC 2.0 message")
        method = message.get("method")
        if not isinstance(method, str):
            # A response to a server-initiated request; this server sends none.
            return None
        is_notification = "id" not in message
        params = message.get("params") or {}
        if is_notification:
            return None
        msg_id = message["id"]
        if not isinstance(params, dict):
            return _error(msg_id, INVALID_PARAMS, "params must be an object")
        try:
            if method == "initialize":
                return _result(msg_id, self._initialize(params))
            if method == "ping":
                return _result(msg_id, {})
            if method == "tools/list":
                return _result(msg_id, {"tools": self.toolset.definitions()})
            if method == "tools/call":
                return self._tools_call(msg_id, params)
        except Exception as exc:  # noqa: BLE001
            log.exception("internal error handling %s", method)
            return _error(msg_id, INTERNAL_ERROR, f"internal error: {exc}")
        return _error(msg_id, METHOD_NOT_FOUND, f"method not found: {method}")

    def _initialize(self, params: dict) -> dict:
        requested = params.get("protocolVersion")
        version = (
            requested if requested in SUPPORTED_PROTOCOL_VERSIONS else SUPPORTED_PROTOCOL_VERSIONS[0]
        )
        return {
            "protocolVersion": version,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": "fuzzmark", "title": "Fuzzmark", "version": __version__},
            "instructions": INSTRUCTIONS,
        }

    def _tools_call(self, msg_id: Any, params: dict) -> dict:
        name = params.get("name")
        args = params.get("arguments") or {}
        if not isinstance(name, str) or not self.toolset.has(name):
            return _error(msg_id, INVALID_PARAMS, f"unknown tool: {name!r}")
        if not isinstance(args, dict):
            return _error(msg_id, INVALID_PARAMS, "arguments must be an object")
        try:
            value = self.toolset.call(name, args)
        except (ToolError, EngineError) as exc:
            return _result(msg_id, _tool_result([_text(str(exc))], is_error=True))
        if isinstance(value, Content):
            return _result(msg_id, _tool_result(value.blocks, is_error=False))
        text = json.dumps(value, ensure_ascii=False, indent=2)
        return _result(msg_id, _tool_result([_text(text)], is_error=False))


def _text(text: str) -> dict:
    return {"type": "text", "text": text}


def _tool_result(content: list[dict], *, is_error: bool) -> dict:
    return {"content": content, "isError": is_error}


def _result(msg_id: Any, result: dict) -> dict:
    return {"jsonrpc": "2.0", "id": msg_id, "result": result}


def _error(msg_id: Any, code: int, message: str) -> dict:
    return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": code, "message": message}}


def _id_of(message: Any) -> Any:
    return message.get("id") if isinstance(message, dict) else None
