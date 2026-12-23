"""One set of texts for every interface (issue #146).

The plan, outcome and fix texts are backend/core's: the CLI prints them
and the GUI shows them, both the same functions. What the texts say is
tested in test_consent_flow.py, test_consent_robustness.py and
test_gui_truthful_status.py.
"""

from backend import linux_setup_cli as cli
from backend.core import texts
from gui import consent

NAMES = ("format_plan", "format_applied", "format_fix_plan")


def test_the_cli_prints_the_texts_of_backend_core():
    for name in NAMES:
        assert getattr(cli, name) is getattr(texts, name), name


def test_the_gui_shows_the_texts_of_backend_core():
    for name in NAMES:
        assert getattr(consent, name) is getattr(texts, name), name


def test_the_harden_review_shows_the_plan_text_of_backend_core():
    plan = {"mode": "plan", "profile": "desktop",
            "actions": [{"type": "package", "target": "aide", "action": "install"}]}
    assert consent.harden_review_texts(plan)[1] == texts.format_plan(plan)
