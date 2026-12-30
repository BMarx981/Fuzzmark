"""Taking an approval back: the baseline it replaced returns, or goes."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.server.routes import RouteError, dispatch
from fuzzmark.server import review_state


@pytest.fixture(autouse=True)
def _forget() -> None:
    review_state.clear()


class _Site:
    """A project whose run took `home`, and `home` again in the variant `bad`."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.path = str(root / "project.json")
        Path(self.path).write_text(
            json.dumps({"name": "demo", "base_url": "http://x/", "baselines": "baselines"}),
            encoding="utf-8",
        )
        self.baseline = root / "baselines" / "home.png"
        self.bad = root / "baselines" / "@smoke" / "bad" / "home.png"

    def approve(self, content: bytes, **extra: object) -> list[dict]:
        capture = self.root / "run" / "home.png"
        capture.parent.mkdir(exist_ok=True)
        capture.write_bytes(content)
        shot = {"name": "home", "step_index": 0, "screenshot_path": str(capture)}
        result = {"test_name": "smoke", "captures": [shot, {**shot, "variant": "bad"}]}
        body = {"path": self.path, "result": result, "variants": ["default"], **extra}
        return dispatch("POST", "/api/projects/baselines/approve", body)["written"]

    def undo(self, approvals: list[dict]) -> dict:
        return dispatch("POST", "/api/projects/baselines/undo",
                        {"path": self.path, "test_name": "smoke", "approvals": approvals})


@pytest.fixture
def site(tmp_path: Path) -> _Site:
    return _Site(tmp_path)


def test_the_replaced_baseline_comes_back(site: _Site) -> None:
    site.approve(b"first")
    written = site.approve(b"second")
    assert site.baseline.read_bytes() == b"second"
    body = site.undo(written)
    assert [u["action"] for u in body["undone"]] == ["restored"] and body["skipped"] == []
    assert site.baseline.read_bytes() == b"first"


def test_a_baseline_the_approval_made_goes(site: _Site) -> None:
    written = site.approve(b"first", variants=["default", "bad"])
    assert site.bad.is_file()
    assert [u["action"] for u in site.undo(written)["undone"]] == ["removed", "removed"]
    assert not site.baseline.exists() and not site.bad.exists()


def test_only_the_approvals_named_are_taken_back(site: _Site) -> None:
    site.approve(b"first", variants=["default", "bad"])
    written = site.approve(b"second", variants=["default", "bad"])
    site.undo([w for w in written if w.get("variant") == "bad"])
    assert site.baseline.read_bytes() == b"second"
    assert site.bad.read_bytes() == b"first"


def test_an_approval_is_taken_back_once_and_only_the_latest(site: _Site) -> None:
    site.approve(b"first")
    site.approve(b"second")
    written = site.approve(b"third")
    site.undo(written)
    again = site.undo(written)
    assert again["undone"] == [] and again["skipped"][0]["reason"] == "nothing-kept"
    assert site.baseline.read_bytes() == b"second"


def test_a_baseline_changed_since_is_left_alone(site: _Site) -> None:
    site.approve(b"first")
    written = site.approve(b"second")
    site.baseline.write_bytes(b"from git")
    body = site.undo(written)
    assert body["undone"] == [] and body["skipped"][0]["reason"] == "changed-since"
    assert site.baseline.read_bytes() == b"from git"


def test_a_file_no_approval_wrote_is_never_touched(site: _Site) -> None:
    other = site.root / "notes.txt"
    other.write_text("mine", encoding="utf-8")
    body = site.undo([{"target_path": str(other)}, {"target_path": site.path}])
    assert [s["reason"] for s in body["skipped"]] == ["nothing-kept", "nothing-kept"]
    assert other.read_text(encoding="utf-8") == "mine" and Path(site.path).is_file()


def test_what_is_kept_stays_out_of_the_baselines_and_of_git(site: _Site) -> None:
    site.approve(b"first")
    site.approve(b"second")
    assert [p.name for p in (site.root / "baselines").rglob("*")] == ["home.png"]
    assert (site.root / ".fuzzmark" / ".gitignore").read_text(encoding="utf-8") == "*\n"


def test_a_dry_run_keeps_nothing(site: _Site) -> None:
    site.approve(b"first")
    written = site.approve(b"second")
    site.approve(b"third", dry_run=True)
    site.undo(written)
    assert site.baseline.read_bytes() == b"first"


def test_claude_can_see_that_an_approval_was_taken_back(site: _Site) -> None:
    written = site.approve(b"first")
    site.undo(written)
    site.undo(written)
    [project] = dispatch("GET", "/api/review/state", {"project": site.path})["projects"]
    undone, approved = project["approvals"]
    assert undone["undone"] is True and undone["captures"] == ["home"]
    assert "undone" not in approved


@pytest.mark.parametrize("bad", [None, "x", [{}], [{"target_path": ""}], ["x"]])
def test_malformed_approvals_are_refused(site: _Site, bad: object) -> None:
    with pytest.raises(RouteError, match="'approvals' must be a list"):
        dispatch("POST", "/api/projects/baselines/undo", {"path": site.path, "approvals": bad})
