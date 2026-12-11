"""Capture and replay a logged-in browser session for authenticated runs.

The engine never injects into the site under test (spec §4). Auth is handled
by capturing Playwright's `storage_state` once via `capture_session` and
passing the resulting JSON to driver/capture/scanner/extractor on later runs.
`capture_login` is the project-level form: the user says when they are done, and
the login is replayed once before it is kept.
"""

from .capture import SessionCaptureResult, capture_session
from .load import SessionError, validate_session
from .login import LoginResult, capture_login
from .store import delete_project_session, write_project_session, write_session

__all__ = [
    "LoginResult",
    "SessionCaptureResult",
    "SessionError",
    "capture_login",
    "capture_session",
    "delete_project_session",
    "validate_session",
    "write_project_session",
    "write_session",
]
