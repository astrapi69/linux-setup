"""Checks of findings, check reports and plans (issue #146).

The model is in backend/core/findings.py and backend/core/plan.py.
"""

from ..core import findings as finding_model
from ..core import plan as plan_model
from .problem import Problem, fields_problems, non_empty_problems


def finding_problems(finding, path="finding"):
    """Problems of one finding."""
    if not isinstance(finding, dict):
        return [Problem(path, "is not an object")]
    problems = fields_problems(finding, finding_model.FINDING_FIELDS,
                               finding_model.OPTIONAL_FINDING_FIELDS, path)
    problems.extend(non_empty_problems(finding, finding_model.NON_EMPTY_FINDING_FIELDS, path))
    for field, allowed in (("severity", finding_model.SEVERITIES),
                           ("status", finding_model.STATUSES)):
        value = finding.get(field)
        if isinstance(value, str) and value not in allowed:
            problems.append(Problem(f"{path}.{field}", f"is not one of {', '.join(allowed)}"))
    return problems


def findings_problems(findings, path="findings"):
    """Problems of a findings list, each finding by its index."""
    if not isinstance(findings, list):
        return [Problem(path, "is not a list")]
    problems = []
    for index, finding in enumerate(findings):
        problems.extend(finding_problems(finding, f"{path}[{index}]"))
    return problems


def report_problems(report, path="report"):
    """Problems of a check report: the process, AIDE or compliance check's
    document, or the backend's error document in its place."""
    if not isinstance(report, dict):
        return [Problem(path, "is not an object")]
    problems = fields_problems(report, finding_model.REPORT_FIELDS,
                               finding_model.OPTIONAL_REPORT_FIELDS, path)
    if isinstance(report.get("findings"), list):
        problems.extend(findings_problems(report["findings"], f"{path}.findings"))
    return problems


def action_problems(action, path="action"):
    """Problems of one action of a plan."""
    if not isinstance(action, dict):
        return [Problem(path, "is not an object")]
    problems = fields_problems(action, plan_model.ACTION_FIELDS,
                               plan_model.OPTIONAL_ACTION_FIELDS, path)
    problems.extend(non_empty_problems(action, tuple(plan_model.ACTION_FIELDS), path))
    return problems


def plan_problems(plan, path="plan"):
    """Problems of a plan, or of the error document that stands for one."""
    if not isinstance(plan, dict):
        return [Problem(path, "is not an object")]
    if "error" in plan:
        problems = fields_problems(plan, plan_model.ERROR_FIELDS,
                                   plan_model.OPTIONAL_ERROR_FIELDS, path)
        problems.extend(non_empty_problems(plan, ("error",), path))
        return problems
    problems = fields_problems(plan, plan_model.PLAN_FIELDS, {}, path)
    if isinstance(plan.get("mode"), str) and plan["mode"] != plan_model.PLAN_MODE:
        problems.append(Problem(f"{path}.mode", f"is not {plan_model.PLAN_MODE}"))
    if isinstance(plan.get("actions"), list):
        for index, action in enumerate(plan["actions"]):
            problems.extend(action_problems(action, f"{path}.actions[{index}]"))
    return problems
