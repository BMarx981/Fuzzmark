"""Agent bridge: lets an MCP client such as Claude Code drive the engine.

`fuzzmark mcp` runs an MCP server on stdio whose tools call the engine's
local HTTP API. It connects to the engine the desktop app advertises in the
discovery file, or starts a private one when the app isn't open. Browser-free:
all browser work happens inside the engine process.
"""

from .client import EngineClient, EngineError, EngineUnavailable
from .connect import EngineLocator
from .mcp_server import McpServer
from .tools import ToolError, Toolset


def run_stdio_server(locator: EngineLocator) -> None:
    """Serve MCP on this process's stdin/stdout until EOF, then stop any private engine."""
    import sys

    server = McpServer(Toolset(locator))
    try:
        server.serve(sys.stdin, sys.stdout)
    finally:
        locator.close()


__all__ = [
    "EngineClient",
    "EngineError",
    "EngineLocator",
    "EngineUnavailable",
    "McpServer",
    "ToolError",
    "Toolset",
    "run_stdio_server",
]
