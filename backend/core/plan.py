"""What a plan is (issues #86, #146).

provision-security.sh plan writes the actions harden would take, one per
plan_add call; the user consents to exactly that list. Type, target and
action of an action are open words: the script adds new ones (an action
such as "conditional" or "not-run" describes what harden will do), and
the model does not keep a closed list of them.

When the plan cannot be made, the backend returns an error document
instead (backend/linux_setup_backend.py run_plan).
"""

PLAN_MODE = "plan"

# Field -> type of a plan document.
PLAN_FIELDS = {
    "mode": str,
    "profile": str,
    "actions": list,
}

# Field -> type of an action; all three are never empty.
ACTION_FIELDS = {
    "type": str,
    "target": str,
    "action": str,
}
# note says in words what the action means for the user (plan_add's fifth
# argument, such as the SSH baseline's); format_plan shows it on its own
# line.
OPTIONAL_ACTION_FIELDS = {
    "detail": str,
    "note": str,
}

# Field -> type of the error document; error is never empty.
ERROR_FIELDS = {
    "error": str,
    "actions": list,
}
OPTIONAL_ERROR_FIELDS = {
    "stderr": str,
}
