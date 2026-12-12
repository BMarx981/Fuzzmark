"""Pure tests for the baseline approval flow.

No browser; on-disk fixtures live in `tmp_path` only.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark import cli
from fuzzmark.baselines import (
    NEW,
    UPDATED,
    ApprovalPlan,
    apply_approval,
    baseline_path,
    existing_baselines,
    plan_approval,
)


def _write_png(path: Path, content: bytes = b"\x89PNG\r\n\x1a\n<capture>") -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content)
    return path


def _run_result(tmp_path: Path, *names: str, test_name: str = "demo") -> dict:
    captures = []
    for idx, name in enumerate(names):
        src = _write_png(tmp_path / "captures" / f"{name}.png", f"<{name}>".encode())
        captures.append(
            {"name": name, "step_index": idx, "screenshot_path": str(src)}
        )
    return {"test_name": test_name, "captures": captures}


class TestStore:
    def test_baseline_path_uses_png(self, tmp_path: Path) -> None:
        assert baseline_path(tmp_path, "home") == tmp_path / "home.png"

    def test_existing_baselines_lists_png_stems(self, tmp_path: Path) -> None:
        _write_png(tmp_path / "a.png")
        _write_png(tmp_path / "b.png")
        (tmp_path / "notes.txt").write_text("ignored")
        assert existing_baselines(tmp_path) == {"a", "b"}

    def test_existing_baselines_handles_missing_dir(self, tmp_path: Path) -> None:
        assert existing_baselines(tmp_path / "nope") == set()

    def test_baseline_path_nests_under_viewport(self, tmp_path: Path) -> None:
        assert (
            baseline_path(tmp_path, "home", viewport="mobile")
            == tmp_path / "mobile" / "home.png"
        )

    def test_existing_baselines_scoped_to_viewport(self, tmp_path: Path) -> None:
        _write_png(tmp_path / "flat.png")
        _write_png(tmp_path / "mobile" / "a.png")
        _write_png(tmp_path / "mobile" / "b.png")
        _write_png(tmp_path / "desktop" / "a.png")
        assert existing_baselines(tmp_path) == {"flat"}
        assert existing_baselines(tmp_path, viewport="mobile") == {"a", "b"}
        assert existing_baselines(tmp_path, viewport="desktop") == {"a"}
        assert existing_baselines(tmp_path, viewport="missing") == set()


class TestPlan:
    def test_plans_every_capture_when_no_filter(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home", "checkout")
        plan = plan_approval(run, tmp_path / "baselines")
        names = [a.capture_name for a in plan.approvals]
        assert names == ["home", "checkout"]
        assert all(a.action == NEW for a in plan.approvals)
        assert plan.skipped == []

    def test_filter_includes_only_named_captures(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home", "checkout", "thanks")
        plan = plan_approval(run, tmp_path / "baselines", capture_names=["home", "thanks"])
        names = [a.capture_name for a in plan.approvals]
        assert names == ["home", "thanks"]
        reasons = {(s.capture_name, s.reason) for s in plan.skipped}
        assert reasons == {("checkout", "not-selected")}

    def test_filter_records_unknown_names(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home")
        plan = plan_approval(run, tmp_path / "baselines", capture_names=["home", "ghost"])
        reasons = {(s.capture_name, s.reason) for s in plan.skipped}
        assert reasons == {("ghost", "unknown")}

    def test_existing_baseline_marks_action_updated(self, tmp_path: Path) -> None:
        base = tmp_path / "baselines"
        _write_png(base / "home.png", b"<old>")
        run = _run_result(tmp_path, "home", "checkout")
        plan = plan_approval(run, base)
        by_name = {a.capture_name: a.action for a in plan.approvals}
        assert by_name == {"home": UPDATED, "checkout": NEW}

    def test_skips_capture_with_missing_source_file(self, tmp_path: Path) -> None:
        run = {
            "test_name": "demo",
            "captures": [
                {
                    "name": "home",
                    "step_index": 0,
                    "screenshot_path": str(tmp_path / "missing.png"),
                }
            ],
        }
        plan = plan_approval(run, tmp_path / "baselines")
        assert plan.approvals == []
        reasons = {(s.capture_name, s.reason) for s in plan.skipped}
        assert reasons == {("home", "source-not-found")}

    def test_target_path_lives_under_baselines_dir(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home")
        base = tmp_path / "baselines"
        plan = plan_approval(run, base)
        assert plan.approvals[0].target_path == str(base / "home.png")


class TestApply:
    def test_writes_baseline_files(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home", "checkout")
        base = tmp_path / "baselines"
        plan = plan_approval(run, base)
        result = apply_approval(plan)

        assert result.dry_run is False
        assert {a.capture_name for a in result.written} == {"home", "checkout"}
        assert (base / "home.png").read_bytes() == b"<home>"
        assert (base / "checkout.png").read_bytes() == b"<checkout>"

    def test_dry_run_writes_nothing(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home")
        base = tmp_path / "baselines"
        plan = plan_approval(run, base)
        result = apply_approval(plan, dry_run=True)

        assert result.dry_run is True
        assert len(result.written) == 1
        assert not (base / "home.png").exists()

    def test_overwrites_existing_baseline(self, tmp_path: Path) -> None:
        base = tmp_path / "baselines"
        _write_png(base / "home.png", b"<old>")
        run = _run_result(tmp_path, "home")
        result = apply_approval(plan_approval(run, base))

        assert (base / "home.png").read_bytes() == b"<home>"
        assert result.written[0].action == UPDATED

    def test_creates_baselines_dir_if_missing(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home")
        base = tmp_path / "fresh" / "baselines"
        apply_approval(plan_approval(run, base))
        assert (base / "home.png").exists()

    def test_carries_skipped_through_to_result(self, tmp_path: Path) -> None:
        run = _run_result(tmp_path, "home", "checkout")
        plan = plan_approval(run, tmp_path / "baselines", capture_names=["home"])
        result = apply_approval(plan)
        reasons = {(s.capture_name, s.reason) for s in result.skipped}
        assert reasons == {("checkout", "not-selected")}


class TestViewports:
    def _viewport_run(self, tmp_path: Path) -> dict:
        captures = []
        for idx, (name, vp) in enumerate(
            [("home", "desktop"), ("home", "mobile"), ("checkout", "desktop")]
        ):
            src = _write_png(
                tmp_path / "shots" / vp / f"{name}.png",
                f"<{vp}-{name}>".encode(),
            )
            captures.append(
                {
                    "name": name,
                    "step_index": idx,
                    "screenshot_path": str(src),
                    "viewport": vp,
                }
            )
        return {"test_name": "demo", "captures": captures}

    def test_plan_targets_are_viewport_nested(self, tmp_path: Path) -> None:
        run = self._viewport_run(tmp_path)
        base = tmp_path / "baselines"
        plan = plan_approval(run, base)

        targets = {
            (a.capture_name, Path(a.target_path).relative_to(base).as_posix())
            for a in plan.approvals
        }
        assert targets == {
            ("home", "desktop/home.png"),
            ("home", "mobile/home.png"),
            ("checkout", "desktop/checkout.png"),
        }
        assert all(a.action == NEW for a in plan.approvals)

    def test_apply_writes_per_viewport_files(self, tmp_path: Path) -> None:
        run = self._viewport_run(tmp_path)
        base = tmp_path / "baselines"
        apply_approval(plan_approval(run, base))

        assert (base / "desktop" / "home.png").read_bytes() == b"<desktop-home>"
        assert (base / "mobile" / "home.png").read_bytes() == b"<mobile-home>"
        assert (base / "desktop" / "checkout.png").read_bytes() == b"<desktop-checkout>"

    def test_per_viewport_update_action_is_independent(self, tmp_path: Path) -> None:
        run = self._viewport_run(tmp_path)
        base = tmp_path / "baselines"
        _write_png(base / "desktop" / "home.png", b"<old>")
        plan = plan_approval(run, base)

        by_target = {
            Path(a.target_path).relative_to(base).as_posix(): a.action
            for a in plan.approvals
        }
        assert by_target["desktop/home.png"] == UPDATED
        assert by_target["mobile/home.png"] == NEW

    def test_name_filter_matches_across_viewports(self, tmp_path: Path) -> None:
        run = self._viewport_run(tmp_path)
        plan = plan_approval(
            run, tmp_path / "baselines", capture_names=["home"]
        )
        assert {a.capture_name for a in plan.approvals} == {"home"}
        assert len(plan.approvals) == 2  # home @ desktop and home @ mobile


class TestVariants:
    def _run(self, tmp_path: Path) -> dict:
        captures = []
        for variant in (None, "bad", "plus"):
            for vp in ("desktop", "mobile"):
                src = _write_png(tmp_path / "shots" / str(variant) / f"{vp}.png", f"{variant}@{vp}".encode())
                row = {"name": "end", "step_index": 3, "screenshot_path": str(src), "viewport": vp}
                captures.append(row if variant is None else {**row, "variant": variant})
        rows = [{"id": v} for v in ("default", "bad", "plus", "stuck")]
        return {"test_name": "Contact / form", "captures": captures, "variants": rows}

    def _targets(self, plan: ApprovalPlan, base: Path) -> set[str]:
        return {Path(a.target_path).relative_to(base).as_posix() for a in plan.approvals}

    def test_path_nests_under_the_viewport_test_and_variant(self, tmp_path: Path) -> None:
        path = baseline_path(tmp_path, "end", "mobile", variant="bad", test_name="Contact / form")
        assert path == tmp_path / "mobile" / "@Contact---form" / "bad" / "end.png"
        path = baseline_path(tmp_path, "end", variant="bad", test_name="t")
        assert path == tmp_path / "@t" / "bad" / "end.png"

    def test_the_control_keeps_the_key_it_always_had(self, tmp_path: Path) -> None:
        assert baseline_path(tmp_path, "end", variant="default", test_name="t") == tmp_path / "end.png"

    def test_existing_baselines_scoped_to_a_variant(self, tmp_path: Path) -> None:
        _write_png(tmp_path / "end.png")
        _write_png(tmp_path / "@t" / "bad" / "after.png")
        assert existing_baselines(tmp_path) == {"end"}
        assert existing_baselines(tmp_path, variant="bad", test_name="t") == {"after"}

    def test_every_variant_lands_on_its_own_key(self, tmp_path: Path) -> None:
        base = tmp_path / "baselines"
        result = apply_approval(plan_approval(self._run(tmp_path), base))
        assert len(result.written) == 6 and result.skipped == []
        assert (base / "desktop" / "end.png").read_bytes() == b"None@desktop"
        folder = base / "mobile" / "@Contact---form"
        assert (folder / "bad" / "end.png").read_bytes() == b"bad@mobile"
        assert (folder / "plus" / "end.png").read_bytes() == b"plus@mobile"
        assert [w.to_dict().get("variant") for w in result.written] == [None, None, "bad", "bad", "plus", "plus"]
        assert "variant" not in result.written[0].to_dict()

    def test_variants_filter(self, tmp_path: Path) -> None:
        base = tmp_path / "baselines"
        plan = plan_approval(self._run(tmp_path), base, variants=["default", "bad"])
        assert self._targets(plan, base) == {
            "desktop/end.png", "mobile/end.png",
            "desktop/@Contact---form/bad/end.png", "mobile/@Contact---form/bad/end.png",
        }
        assert {(s.variant, s.reason) for s in plan.skipped} == {("plus", "not-selected")}

    def test_both_filters_must_match(self, tmp_path: Path) -> None:
        plan = plan_approval(self._run(tmp_path), tmp_path, capture_names=["other"], variants=["bad"])
        assert plan.approvals == []
        assert [s.capture_name for s in plan.skipped if s.reason == "unknown"] == ["other"]

    def test_a_name_left_out_by_the_variant_filter_is_not_unknown(self, tmp_path: Path) -> None:
        run = self._run(tmp_path)
        run["captures"][-1]["name"] = "only-plus"
        plan = plan_approval(run, tmp_path, capture_names=["only-plus"], variants=["bad"])
        assert {s.reason for s in plan.skipped} == {"not-selected"}

    def test_unknown_and_captureless_variants_are_named(self, tmp_path: Path) -> None:
        plan = plan_approval(self._run(tmp_path), tmp_path, variants=["nope", "stuck"])
        assert plan.approvals == []
        named = [(s.variant, s.reason) for s in plan.skipped if not s.capture_name]
        assert named == [("nope", "unknown-variant"), ("stuck", "no-captures")]

    def test_cli_takes_variants(self, tmp_path: Path, capsys) -> None:
        result = tmp_path / "result.json"
        result.write_text(json.dumps(self._run(tmp_path)), encoding="utf-8")
        base = tmp_path / "baselines"
        cli.main(["approve", str(result), "--baselines", str(base), "--variants", "bad"])
        assert json.loads(capsys.readouterr().out)["written_count"] == 2
        assert not (base / "desktop" / "end.png").exists()
        assert (base / "desktop" / "@Contact---form" / "bad" / "end.png").exists()
