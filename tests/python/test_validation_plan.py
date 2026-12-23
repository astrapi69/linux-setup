"""Every plan the script and the backend write fits the model (issue #146).

The plan writer of provision-security.sh runs as the script has it
(script_producers.py), fed one action for each plan_add call of the
script, so every type and every action word the script uses today is in
it. The model is backend/core/plan.py, the check
backend/validation/documents.py.
"""

import os
import re
import subprocess

import pytest

from backend import linux_setup_backend as backend
from backend.validation.documents import action_problems, plan_problems
from backend.validation.problem import Problem
from script_producers import run_writer, script_text

PROVISION = script_text("provision-security.sh")

# The first three arguments of a call: type, target (one word or a double-
# quoted string) and the action word. The definition plan_add() is no call.
PLAN_ADD = re.compile(r'\bplan_add\s+(\S+)\s+("[^"]*"|\S+)\s+(\S+)')


def _calls():
    return [(t, target.strip('"'), action) for t, target, action in PLAN_ADD.findall(PROVISION)]


def test_every_action_of_the_scripts_plan_fits_the_model(tmp_path):
    calls = _calls()
    assert len(calls) >= 10
    actions = tmp_path / "actions.tsv"
    actions.write_text("".join(f"{t}\t{target}\t{action}\tdetail of {t}\n"
                               for t, target, action in calls), encoding="utf-8")
    plan = run_writer("provision-security.sh", tmp_path / "plan.json", actions, "desktop")
    assert [a["action"] for a in plan["actions"]] == [action for _, _, action in calls]
    assert plan_problems(plan) == []


def test_a_plan_without_actions_and_details_fits_the_model(tmp_path):
    actions = tmp_path / "actions.tsv"
    actions.write_text("package\taide\tinstall\t\n", encoding="utf-8")
    plan = run_writer("provision-security.sh", tmp_path / "plan.json", actions, "server")
    assert plan["actions"] == [{"type": "package", "target": "aide", "action": "install"}]
    assert plan_problems(plan) == []
    actions.write_text("", encoding="utf-8")
    assert plan_problems(run_writer("provision-security.sh", tmp_path / "empty.json",
                                    actions, "minimal")) == []


def test_an_action_with_a_note_fits_the_model(tmp_path):
    # plan_add's fifth argument, a note in words, becomes the key "note".
    actions = tmp_path / "actions.tsv"
    actions.write_text("config\t/etc/ssh/sshd_config.d/00-linux-setup.conf\tcreate\t/src/ssh\t"
                       "what the change means\n"
                       "config\t/etc/sysctl.d/99-linux-setup.conf\tcreate\t/src/sysctl\n",
                       encoding="utf-8")
    plan = run_writer("provision-security.sh", tmp_path / "plan.json", actions, "desktop")
    assert plan["actions"][0]["note"] == "what the change means"
    assert "note" not in plan["actions"][1]
    assert plan_problems(plan) == []


@pytest.mark.parametrize("profile", ["desktop", "server", "minimal"])
def test_the_plan_the_backend_returns_fits_the_model(profile):
    # The whole way: the script in plan mode (no root, changes nothing),
    # then run_plan's reading of the file it wrote.
    plan = backend.run_plan(profile)
    assert "error" not in plan, plan
    assert plan_problems(plan) == []


# --- the backend's error documents --------------------------------------------

def test_the_error_document_of_a_plan_that_failed(monkeypatch):
    def fails(cmd, **kwargs):
        return subprocess.CompletedProcess(cmd, 3, stdout="", stderr="unknown profile\n")

    monkeypatch.setattr(backend.subprocess, "run", fails)
    plan = backend.run_plan("desktop")
    assert plan["error"] == "plan failed (rc=3)"
    assert plan_problems(plan) == []


def test_the_error_document_of_a_plan_that_left_no_file(monkeypatch):
    def leaves_nothing(cmd, env=None, **kwargs):
        os.unlink(env["LS_PLAN_OUT"])
        return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

    monkeypatch.setattr(backend.subprocess, "run", leaves_nothing)
    plan = backend.run_plan("desktop")
    assert "No such file" in plan["error"]
    assert plan_problems(plan) == []


def test_the_error_document_of_a_missing_script(monkeypatch, tmp_path):
    monkeypatch.setattr(backend, "__file__", str(tmp_path / "backend" / "linux_setup_backend.py"))
    plan = backend.run_plan("desktop")
    assert plan == {"error": "provision-security.sh not found", "actions": []}
    assert plan_problems(plan) == []


# --- what the check reports ---------------------------------------------------

ACTION = {"type": "package", "target": "aide", "action": "install"}
PLAN = {"mode": "plan", "profile": "desktop", "actions": [ACTION]}


@pytest.mark.parametrize("plan, expected", [
    ({k: v for k, v in PLAN.items() if k != "actions"}, [Problem("plan.actions", "is missing")]),
    ({**PLAN, "actions": {"0": ACTION}}, [Problem("plan.actions", "is not a list")]),
    ({**PLAN, "mode": "harden"}, [Problem("plan.mode", "is not plan")]),
    ({**PLAN, "profile": None}, [Problem("plan.profile", "is not a string")]),
    ({**PLAN, "actions": [{**ACTION, "target": ""}]},
     [Problem("plan.actions[0].target", "is empty")]),
    ({**PLAN, "actions": [ACTION, "install aide"]},
     [Problem("plan.actions[1]", "is not an object")]),
    ({**PLAN, "actions": [{**ACTION, "note": 1}]},
     [Problem("plan.actions[0].note", "is not a string")]),
    ({"error": "", "actions": []}, [Problem("plan.error", "is empty")]),
    ({"error": "plan failed (rc=1)"}, [Problem("plan.actions", "is missing")]),
    ({"error": "plan failed (rc=1)", "stderr": 1, "actions": []},
     [Problem("plan.stderr", "is not a string")]),
    ([ACTION], [Problem("plan", "is not an object")]),
], ids=["no-actions", "actions-not-a-list", "other-mode", "profile-null", "empty-target",
        "action-not-an-object", "note-number", "empty-error", "error-without-actions", "stderr-number",
        "not-an-object"])
def test_a_plan_the_model_does_not_accept(plan, expected):
    assert plan_problems(plan) == expected


def test_an_action_with_a_word_the_model_has_not_seen_is_accepted():
    assert action_problems({"type": "kernel", "target": "linux-image", "action": "pin",
                            "detail": "new"}) == []


@pytest.mark.parametrize("value", [None, 0, "", [], [[]], {"actions": None}, b"x", 1.5])
def test_the_checks_never_raise(value):
    for check in (plan_problems, action_problems):
        assert isinstance(check(value), list)
