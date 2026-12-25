"""What the daemon hands back of a document a script wrote (issue #146).

The plan of Preview and Harden, the report of ProcessCheck, AideCheck and
ComplianceScan, and the findings of a run (Audit, Fix) and of the stored
last run (GetLatest) come from a script. The model of each is in
backend/core, its check in backend/validation/documents.py.

The daemon checks each before it hands it on. A document the model takes,
and an error document the backend built, go back as they are. One the
model refuses becomes the backend's error document, whose text names the
problems by place and never repeats a value of the document; Preview binds
no consent to it and Harden applies nothing. A run whose findings the model
refuses goes back without a findings list and with findings_error. The
profile of ComplianceScan reaches the script only in the form of a profile
id.
"""

import asyncio
import json

import pytest
from dbus_next.errors import DBusError

from backend import auth
from backend import linux_setupd
from backend.validation import names
from gui import findings_logic

CALLER = ":1.77"

FINDING = {"id": "ssh.permit_root_login", "title": "SSH permits root login",
           "severity": "high", "status": "unfixed", "source": "baseline"}
PLAN = {"mode": "plan", "profile": "desktop",
        "actions": [{"type": "package", "target": "aide", "action": "install"}]}
PLAN_ERROR = {"error": "plan failed (rc=1)", "stderr": "Unknown profile", "actions": []}
REPORT = {"source": "aide", "checked": 1, "findings": [FINDING], "output": "1 file checked\n"}
REPORT_ERROR = {"error": "aide not installed", "findings": [], "returncode": 2,
                "stderr": "aide not installed\n", "output": ""}
RUN = {"mode": "audit", "profile": "desktop", "quick": True, "ts": "2026-12-24T12:00:00+00:00",
       "artifacts": {"log": "/var/log/linux-setup/run.log", "json": None, "report_md": None},
       "findings": [FINDING], "output": "", "returncode": 0, "ok": True}

# Documents the model refuses, each with the first problem the check names.
REFUSED_REPORTS = {
    "finding-without-id": ({"source": "aide", "findings": [
        {k: v for k, v in FINDING.items() if k != "id"}]}, "report.findings[0].id is missing"),
    "unknown-severity": ({"source": "aide", "findings": [dict(FINDING, severity="critical")]},
                         "report.findings[0].severity is not one of info, low, medium, high"),
    "findings-not-a-list": ({"source": "aide", "findings": {"id": "x"}},
                            "report.findings is not a list"),
    "no-findings": ({"source": "aide"}, "report.findings is missing"),
    "not-an-object": ([FINDING], "report is not an object"),
}
REFUSED_PLANS = {
    "action-without-target": ({"mode": "plan", "profile": "desktop",
                               "actions": [{"type": "package", "action": "install"}]},
                              "plan.actions[0].target is missing"),
    "action-with-empty-type": ({"mode": "plan", "profile": "desktop",
                                "actions": [{"type": "", "target": "aide", "action": "install"}]},
                               "plan.actions[0].type is empty"),
}
REFUSED_FINDINGS = {
    "finding-without-source": ([{k: v for k, v in FINDING.items() if k != "source"}],
                               "findings[0].source is missing"),
    "finding-not-an-object": (["ssh.permit_root_login"], "findings[0] is not an object"),
    "unknown-status": ([dict(FINDING, status="open")],
                       "findings[0].status is not one of ok, unfixed"),
}

CHECKS = {
    "ProcessCheck": ("run_process_check", ()),
    "AideCheck": ("run_aide_check", ()),
    "ComplianceScan": ("run_compliance_scan", ("cis",)),
}


@pytest.fixture
def svc(monkeypatch):
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    return linux_setupd.LinuxSetupService(bus=None)


def _call(svc, method, *args):
    """The method's reply, parsed, for a call from CALLER."""
    async def run():
        token = auth.current_sender.set(CALLER)
        try:
            return json.loads(await getattr(svc, method).__wrapped__(svc, *args))
        finally:
            auth.current_sender.reset(token)

    return asyncio.run(run())


def _check_returns(monkeypatch, method, doc):
    function, args = CHECKS[method]
    monkeypatch.setattr(linux_setupd, function, lambda *a: doc)
    return args


# --- a document the model takes goes back as it is ------------------------------

def test_a_plan_the_model_takes_goes_back_as_the_script_wrote_it(svc, monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile, **kwargs: PLAN)
    assert _call(svc, "Preview", "desktop") == PLAN
    assert CALLER in svc._preview_hashes


def test_the_error_document_of_a_plan_goes_back_as_it_is(svc, monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile, **kwargs: PLAN_ERROR)
    assert _call(svc, "Preview", "desktop") == PLAN_ERROR
    assert svc._preview_hashes == {}


@pytest.mark.parametrize("method", list(CHECKS))
@pytest.mark.parametrize("doc", [REPORT, REPORT_ERROR], ids=["report", "error-document"])
def test_a_report_the_model_takes_goes_back_as_the_check_wrote_it(svc, monkeypatch, method, doc):
    args = _check_returns(monkeypatch, method, doc)
    assert _call(svc, method, *args) == doc


def test_a_run_whose_findings_the_model_takes_goes_back_as_it_is(svc, monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_provision", lambda *a, **k: (True, RUN))
    assert _call(svc, "Audit", "desktop", True) == RUN
    fix = dict(RUN, mode="fix", profile="ssh.permit_root_login", fix_id="ssh.permit_root_login",
               fix_applied=True)
    monkeypatch.setattr(linux_setupd, "run_provision", lambda *a, **k: (True, fix))
    assert _call(svc, "Fix", "ssh.permit_root_login") == fix


def test_the_stored_last_run_goes_back_as_it_is(svc, monkeypatch):
    latest = {"ts": "2026-12-24T12:01:00+00:00", "state": RUN}
    monkeypatch.setattr(linux_setupd, "get_latest", lambda: latest)
    assert _call(svc, "GetLatest") == latest
    nothing_yet = {"ts": "2026-12-24T12:01:00+00:00", "state": None, "info": "No runs yet."}
    monkeypatch.setattr(linux_setupd, "get_latest", lambda: nothing_yet)
    assert _call(svc, "GetLatest") == nothing_yet


# --- a document the model refuses ---------------------------------------------------

@pytest.mark.parametrize("method", list(CHECKS))
@pytest.mark.parametrize("doc,problem", list(REFUSED_REPORTS.values()), ids=list(REFUSED_REPORTS))
def test_a_report_the_model_refuses_becomes_the_error_document_of_a_check(
        svc, monkeypatch, method, doc, problem):
    args = _check_returns(monkeypatch, method, doc)
    assert _call(svc, method, *args) == {
        "error": f"The report does not match the model: {problem}",
        "findings": [],
    }


def test_the_error_document_of_a_refused_report_keeps_the_scripts_output(svc, monkeypatch):
    doc = dict(REPORT, findings=[dict(FINDING, severity="critical")])
    args = _check_returns(monkeypatch, "AideCheck", doc)
    reply = _call(svc, "AideCheck", *args)
    assert reply["findings"] == []
    assert reply["output"] == REPORT["output"]


def test_the_error_text_names_three_problems_and_counts_the_rest(svc, monkeypatch):
    findings = [dict(FINDING, severity=f"value-{i}") for i in range(5)]
    args = _check_returns(monkeypatch, "ProcessCheck", {"source": "processes", "findings": findings})
    error = _call(svc, "ProcessCheck", *args)["error"]
    assert error == (
        "The report does not match the model: "
        + "; ".join(f"report.findings[{i}].severity is not one of info, low, medium, high"
                    for i in range(3))
        + "; and 2 more"
    )
    # The places and the model's words, never a value of the document.
    assert "value-" not in error


@pytest.mark.parametrize("doc,problem", list(REFUSED_PLANS.values()), ids=list(REFUSED_PLANS))
def test_a_plan_the_model_refuses_is_neither_bound_nor_applied(svc, monkeypatch, doc, problem):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile, **kwargs: doc)
    applied = []
    monkeypatch.setattr(linux_setupd, "run_provision",
                        lambda *a, **k: applied.append(a) or (True, dict(RUN, mode="harden")))
    monkeypatch.setattr(linux_setupd, "_restart_self", lambda: False)
    assert _call(svc, "Preview", "desktop") == {
        "error": f"The plan does not match the model: {problem}",
        "actions": [],
    }
    assert svc._preview_hashes == {}
    with pytest.raises(DBusError) as refused:
        _call(svc, "Harden", "desktop")
    assert refused.value.type == linux_setupd.PLAN_CHANGED
    assert applied == []


@pytest.mark.parametrize("findings,problem", list(REFUSED_FINDINGS.values()),
                         ids=list(REFUSED_FINDINGS))
def test_a_run_whose_findings_the_model_refuses_goes_back_without_them(svc, monkeypatch,
                                                                       findings, problem):
    run = dict(RUN, findings=findings)
    checked = {key: value for key, value in run.items() if key != "findings"}
    checked["findings_error"] = f"The findings do not match the model: {problem}"
    monkeypatch.setattr(linux_setupd, "run_provision", lambda *a, **k: (True, run))
    assert _call(svc, "Audit", "desktop", True) == checked
    latest = {"ts": "2026-12-24T12:01:00+00:00", "state": run}
    monkeypatch.setattr(linux_setupd, "get_latest", lambda: latest)
    assert _call(svc, "GetLatest") == dict(latest, state=checked)


def test_the_gui_shows_a_run_without_its_findings_as_unknown_never_as_all_clear(svc, monkeypatch):
    run = dict(RUN, findings=[dict(FINDING, status="open")])
    monkeypatch.setattr(linux_setupd, "run_provision", lambda *a, **k: (True, run))
    reply = _call(svc, "Audit", "desktop", True)
    assert findings_logic.empty_view_message(reply) != findings_logic.ALL_CLEAR
    text, good = findings_logic.last_run_status(reply)
    assert text.endswith("| audit | findings unknown")
    assert good is False


# --- the profile of ComplianceScan ------------------------------------------------

# What compliance-scan.sh's resolve_profile takes: a full XCCDF profile id
# (xsd:NCName, XCCDF 1.2.1 schema, profileIdType), the part of one after
# xccdf_org.ssgproject.content_profile_, or "cis".
COMPLIANCE_PROFILES = [
    "cis",
    "cis_level1_server",
    "xccdf_org.ssgproject.content_profile_cis_level1_workstation",
    "anssi_bp28_high",
    "pci-dss",
    "standard",
    "stig_gui",
    "e8",
    "0day-baseline",
    "profil_\u00e9tendu",
]
NOT_A_COMPLIANCE_PROFILE = [
    pytest.param("", id="empty"),
    pytest.param("cis level1", id="space"),
    pytest.param("cis\n", id="trailing-newline"),
    pytest.param("ns:cis", id="colon"),
    pytest.param("../cis", id="path"),
    pytest.param("cis;id", id="semicolon"),
    pytest.param("cis|id", id="pipe"),
    pytest.param("cis\x00", id="nul"),
]


def _scanned_profiles(monkeypatch):
    scanned = []
    monkeypatch.setattr(linux_setupd, "run_compliance_scan",
                        lambda profile: scanned.append(profile) or REPORT)
    return scanned


@pytest.mark.parametrize("profile", COMPLIANCE_PROFILES)
def test_compliance_scan_hands_a_profile_id_to_the_script(svc, monkeypatch, profile):
    scanned = _scanned_profiles(monkeypatch)
    assert _call(svc, "ComplianceScan", profile) == REPORT
    assert scanned == [profile]


@pytest.mark.parametrize("profile", NOT_A_COMPLIANCE_PROFILE)
def test_compliance_scan_refuses_any_other_value_before_the_script(svc, monkeypatch, profile):
    scanned = _scanned_profiles(monkeypatch)
    asked = []

    async def allow(bus, action_id=auth.ACTION_ID):
        asked.append(action_id)
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    with pytest.raises(DBusError) as refused:
        _call(svc, "ComplianceScan", profile)
    assert refused.value.type == linux_setupd.INVALID_ARGS
    assert refused.value.text == names.COMPLIANCE_PROFILE_ERROR
    # As for the profile of Preview and Audit: refused before polkit is asked.
    assert asked == []
    assert scanned == []
