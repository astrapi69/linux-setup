"""The CI workflow checks the AIDE configuration with aide itself (.github/workflows/ci.yml).

One case of tests/bats/aide019_compat.bats needs the real aide and is skipped
where aide is missing. The workflow installs aide in the first part of a run
of the whole bats suite, after that part's files, and runs the file once more.

Whether that step runs hangs on text in the workflow: how it recognises a run
of the whole suite, and which part it belongs to. If one of them drifts, the
step is skipped in every part, and nothing turns red: the check is gone
without a sign. That happened once when two changes of the workflow merged
without a conflict. These tests bind the text.
"""

import os
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SELECT = REPO_ROOT / "tests" / "select-bats-files.sh"
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "ci.yml"

AIDE_STEP = "      - name: Check the AIDE configuration with aide itself\n"


def workflow():
    return WORKFLOW.read_text(encoding="utf-8")


def test_the_workflow_knows_a_whole_suite_by_what_the_selection_prints():
    # Without a change to look at, the selection prints what stands for every
    # bats file. The workflow compares the selection with exactly that.
    done = subprocess.run(
        ["bash", str(SELECT)], cwd=REPO_ROOT, capture_output=True, text=True,
        env={"PATH": os.environ["PATH"], "LC_ALL": "C.UTF-8"}, timeout=60,
    )
    assert done.returncode == 0, done.stderr
    everything = done.stdout.rstrip("\n")
    assert everything and "\n" not in everything
    text = workflow()
    assert f'if [ "$(cat "$RUNNER_TEMP/bats-selection")" = "{everything}" ]; then' in text
    assert 'echo "whole-suite=true" >> "$GITHUB_OUTPUT"' in text


def test_the_check_runs_in_the_first_part_of_a_run_of_the_whole_suite():
    text = workflow()
    assert text.count(AIDE_STEP) == 1
    step = text[text.index(AIDE_STEP):]
    step = step[:step.index("\n\n")]
    assert "        if: strategy.job-index == 0 && steps.select.outputs.whole-suite == 'true'\n" in step
    # The step that writes the output carries the id the condition names.
    assert "      - name: Select the bats files\n        id: select\n" in text


def test_the_check_comes_after_the_bats_files_of_its_part():
    # With a real aide in PATH, a harden run of the root tests would go on to
    # initialise an AIDE database: aide is installed only after them, in the
    # job that ran them.
    text = workflow()
    parts = text.index("\n  bats-parts:\n")
    run_bats = text.index("      - name: Run bats\n", parts)
    aide = text.index(AIDE_STEP, parts)
    next_job = text.index("\n  bats:\n", parts)
    assert run_bats < aide < next_job


def test_a_case_that_still_skips_fails_the_step():
    text = workflow()
    step = text[text.index(AIDE_STEP):]
    step = step[:step.index("\n\n")]
    assert "sudo apt-get install -y --no-install-recommends aide\n" in step
    assert 'bats tests/bats/aide019_compat.bats > "$RUNNER_TEMP/aide.tap"' in step
    assert "if grep -q '# skip' \"$RUNNER_TEMP/aide.tap\"; then" in step
