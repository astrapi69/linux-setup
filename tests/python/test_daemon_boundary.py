"""What the daemon hands back of a document a script wrote (issue #146).

The plan of Preview and Harden, the report of ProcessCheck, AideCheck and
ComplianceScan, and the findings of a run (Audit, Fix) and of the stored
last run (GetLatest) come from a script. The model of each is in
backend/core, its check in backend/validation/documents.py.

PIN: the daemon hands every document on as the backend returned it, one
the model refuses included, and hands the profile of ComplianceScan to the
script unchecked.
"""

import asyncio
import json

import pytest

from backend import auth
from backend import linux_setupd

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
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: PLAN)
    assert _call(svc, "Preview", "desktop") == PLAN
    assert CALLER in svc._preview_hashes


def test_the_error_document_of_a_plan_goes_back_as_it_is(svc, monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: PLAN_ERROR)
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


# --- a document the model refuses (PIN: handed on unchecked) --------------------

@pytest.mark.parametrize("method", list(CHECKS))
@pytest.mark.parametrize("doc,problem", list(REFUSED_REPORTS.values()), ids=list(REFUSED_REPORTS))
def test_a_report_the_model_refuses_goes_back_unchecked(svc, monkeypatch, method, doc, problem):
    args = _check_returns(monkeypatch, method, doc)
    assert _call(svc, method, *args) == doc


@pytest.mark.parametrize("doc,problem", list(REFUSED_PLANS.values()), ids=list(REFUSED_PLANS))
def test_a_plan_the_model_refuses_is_bound_and_applied(svc, monkeypatch, doc, problem):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: doc)
    applied = []
    monkeypatch.setattr(linux_setupd, "run_provision",
                        lambda *a, **k: applied.append(a) or (True, dict(RUN, mode="harden")))
    monkeypatch.setattr(linux_setupd, "_restart_self", lambda: False)
    assert _call(svc, "Preview", "desktop") == doc
    assert CALLER in svc._preview_hashes
    _call(svc, "Harden", "desktop")
    assert applied == [("harden",)]


@pytest.mark.parametrize("findings,problem", list(REFUSED_FINDINGS.values()),
                         ids=list(REFUSED_FINDINGS))
def test_a_run_whose_findings_the_model_refuses_goes_back_unchecked(svc, monkeypatch,
                                                                     findings, problem):
    run = dict(RUN, findings=findings)
    monkeypatch.setattr(linux_setupd, "run_provision", lambda *a, **k: (True, run))
    assert _call(svc, "Audit", "desktop", True) == run
    latest = {"ts": "2026-12-24T12:01:00+00:00", "state": run}
    monkeypatch.setattr(linux_setupd, "get_latest", lambda: latest)
    assert _call(svc, "GetLatest") == latest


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
def test_compliance_scan_hands_any_other_value_to_the_script(svc, monkeypatch, profile):
    scanned = _scanned_profiles(monkeypatch)
    assert _call(svc, "ComplianceScan", profile) == REPORT
    assert scanned == [profile]
