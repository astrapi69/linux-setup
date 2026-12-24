"""Which bats files a change has to run (tests/select-bats-files.sh).

The bats job of the CI workflow takes about a quarter of an hour, nearly all
of it in the tests that run the provisioning scripts as root. A change that
touches only Markdown files cannot alter what those scripts do, so the
workflow asks tests/select-bats-files.sh which bats files to run: for such a
change the ones that read documentation, for every other change all of them.

The rule, as these tests pin it:

- no change given, or one that git cannot list, or an empty one: everything;
- a changed file that is not Markdown (*.md), alone or among Markdown files:
  everything, and a rename counts as a removal and an addition, so a script
  renamed to *.md is a changed script;
- only Markdown files: the bats files that name the directory docs/, the path
  of a tracked Markdown file or the path of a changed one (a removed file's
  readers have to run as well), whichever Markdown file changed.

The tests build a small repository and put changes into it. One of them
copies this repository's own bats and Markdown files, so the rule stays bound
to the tests it selects from.
"""

import os
import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
SELECT = REPO_ROOT / "tests" / "select-bats-files.sh"

EVERYTHING = ["tests/bats"]
DOCUMENTATION_TESTS = ["tests/bats/reads_readme.bats", "tests/bats/reads_wiki.bats"]

# No configuration of the machine reaches the small repository.
ENV = {
    "PATH": os.environ["PATH"],
    "HOME": os.devnull,
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_NOSYSTEM": "1",
    "LC_ALL": "C.UTF-8",
}
IDENTITY = ["-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"]


def git(repo, *args):
    return subprocess.run(
        ["git", *IDENTITY, "-C", str(repo), *args],
        check=True, capture_output=True, text=True, env=ENV, timeout=60,
    ).stdout


def write(repo, path, text):
    target = repo / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text, encoding="utf-8")


def commit(repo, message):
    git(repo, "add", "--all")
    git(repo, "commit", "--quiet", "--message", message)


def new_repository(root):
    root.mkdir()
    git(root, "init", "--quiet")
    git(root, "symbolic-ref", "HEAD", "refs/heads/base")
    return root


@pytest.fixture
def repo(tmp_path):
    root = new_repository(tmp_path / "repo")
    write(root, "scripts/tool.sh", "#!/usr/bin/env bash\necho tool\n")
    write(root, "README.md", "# Tool\n")
    write(root, "NOTES.md", "notes\n")
    write(root, "docs/wiki/Guide-&-Reference.md", "# Guide\n\nThe tool prints its name.\n")
    write(root, "tests/bats/reads_wiki.bats",
          '@test "the guide names the tool" {\n'
          '  grep -q tool "$REPO_ROOT/docs/wiki/Guide-&-Reference.md"\n'
          '}\n')
    write(root, "tests/bats/reads_readme.bats",
          '@test "the readme has a title" {\n'
          '  grep -q "^# " "$REPO_ROOT/README.md"\n'
          '}\n')
    # Names a Markdown file as well, but the report of a run, which is not tracked.
    write(root, "tests/bats/runs_tool.bats",
          '@test "the tool writes its report" {\n'
          '  bash "$REPO_ROOT/scripts/tool.sh" > "$BATS_TEST_TMPDIR/latest.md"\n'
          '}\n')
    commit(root, "base")
    return root


def select(repo, *args):
    return subprocess.run(
        ["bash", str(SELECT), *args],
        cwd=repo, capture_output=True, text=True, env=ENV, timeout=60,
    )


def selected(repo, *args):
    proc = select(repo, *args)
    assert proc.returncode == 0, proc.stderr
    return proc.stdout.splitlines()


def test_without_a_change_every_bats_file_runs(repo):
    assert selected(repo) == EVERYTHING


def test_a_changed_wiki_page_runs_the_tests_that_read_documentation(repo):
    write(repo, "docs/wiki/Guide-&-Reference.md", "# Guide\n\nThe tool prints its name, once.\n")
    commit(repo, "wiki")
    assert selected(repo, "HEAD^", "HEAD") == DOCUMENTATION_TESTS


def test_a_markdown_file_no_test_names_runs_the_same_tests(repo):
    write(repo, "NOTES.md", "more notes\n")
    commit(repo, "notes")
    assert selected(repo, "HEAD^", "HEAD") == DOCUMENTATION_TESTS


def test_a_new_markdown_file_runs_the_tests_that_read_documentation(repo):
    write(repo, "docs/wiki/New-Page.md", "# New\n")
    commit(repo, "new page")
    assert selected(repo, "HEAD^", "HEAD") == DOCUMENTATION_TESTS


def test_a_markdown_name_that_git_would_quote_is_still_markdown(repo):
    # Without -z, git prints this path in quotes with the U umlaut as octal
    # escapes, and the quoted form does not end in .md.
    write(repo, "docs/wiki/Übersicht & Fragen.md", "# Übersicht\n")
    commit(repo, "page with a non-ASCII name")
    assert selected(repo, "HEAD^", "HEAD") == DOCUMENTATION_TESTS


def test_a_removed_markdown_file_runs_the_tests_that_named_it(repo):
    git(repo, "rm", "--quiet", "README.md")
    commit(repo, "readme removed")
    assert selected(repo, "HEAD^", "HEAD") == DOCUMENTATION_TESTS


def test_several_commits_of_markdown_are_one_change(repo):
    write(repo, "README.md", "# Tool\n\nMore.\n")
    commit(repo, "readme")
    write(repo, "NOTES.md", "more notes\n")
    commit(repo, "notes")
    assert selected(repo, "HEAD~2", "HEAD") == DOCUMENTATION_TESTS


@pytest.mark.parametrize("path", [
    "scripts/tool.sh",
    "tests/bats/runs_tool.bats",
    "tests/bats/reads_wiki.bats",
    ".github/workflows/ci.yml",
    "docs/wiki/diagram.svg",
    "docs/wiki/Guide.md.txt",
    "Makefile",
])
def test_a_changed_file_that_is_not_markdown_runs_every_bats_file(repo, path):
    write(repo, path, "changed\n")
    commit(repo, "other file")
    assert selected(repo, "HEAD^", "HEAD") == EVERYTHING


def test_markdown_together_with_a_script_runs_every_bats_file(repo):
    write(repo, "README.md", "# Tool\n\nMore.\n")
    write(repo, "scripts/tool.sh", "#!/usr/bin/env bash\necho changed\n")
    commit(repo, "readme and script")
    assert selected(repo, "HEAD^", "HEAD") == EVERYTHING


def test_a_script_renamed_to_markdown_runs_every_bats_file(repo):
    # With rename detection git lists only scripts/tool.md for this change.
    git(repo, "mv", "scripts/tool.sh", "scripts/tool.md")
    commit(repo, "script renamed")
    assert selected(repo, "HEAD^", "HEAD") == EVERYTHING


def test_a_merge_commit_is_compared_with_its_first_parent(repo):
    # The workflow checks a pull request out as its merge commit: the first
    # parent is the base branch, which has moved on with a script change.
    git(repo, "checkout", "--quiet", "-b", "topic")
    write(repo, "docs/wiki/Guide-&-Reference.md", "# Guide\n\nRewritten.\n")
    commit(repo, "wiki on the topic branch")
    git(repo, "checkout", "--quiet", "base")
    write(repo, "scripts/tool.sh", "#!/usr/bin/env bash\necho moved on\n")
    commit(repo, "script on the base branch")
    git(repo, "merge", "--quiet", "--no-ff", "--no-edit", "topic")
    assert selected(repo, "HEAD^1", "HEAD") == DOCUMENTATION_TESTS
    # Seen from the topic branch the same merge brings the script.
    assert selected(repo, "HEAD^2", "HEAD") == EVERYTHING


def test_a_change_git_cannot_list_runs_every_bats_file(repo):
    proc = select(repo, "0" * 40, "HEAD")
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.splitlines() == EVERYTHING
    assert "cannot list the change" in proc.stderr


def test_a_base_that_looks_like_an_option_is_not_passed_to_git(repo, tmp_path):
    target = tmp_path / "written-by-git"
    proc = select(repo, f"--output={target}", "HEAD")
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.splitlines() == EVERYTHING
    assert not target.exists()


def test_an_empty_change_runs_every_bats_file(repo):
    assert selected(repo, "HEAD", "HEAD") == EVERYTHING


@pytest.mark.parametrize("args", [("HEAD",), ("HEAD^", "HEAD", "HEAD")])
def test_one_or_three_arguments_are_a_usage_error(repo, args):
    write(repo, "README.md", "# Tool\n\nMore.\n")
    commit(repo, "readme")
    proc = select(repo, *args)
    assert proc.returncode == 2
    assert proc.stdout == ""
    assert "usage:" in proc.stderr


def test_the_reason_is_written_to_stderr_not_into_the_list(repo):
    write(repo, "README.md", "# Tool\n\nMore.\n")
    commit(repo, "readme")
    proc = select(repo, "HEAD^", "HEAD")
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.splitlines() == DOCUMENTATION_TESTS
    assert "all Markdown" in proc.stderr


def test_in_this_repository_a_wiki_change_runs_the_tests_that_read_the_wiki(tmp_path):
    copy = new_repository(tmp_path / "copy")
    tracked = subprocess.run(
        ["git", "-C", str(REPO_ROOT), "ls-files", "-z", "--", "*.md", "tests/bats/*.bats"],
        check=True, capture_output=True, text=True, timeout=60,
    ).stdout.split("\0")
    paths = [path for path in tracked if path]
    assert any(path.endswith(".bats") for path in paths)
    assert any(path.endswith(".md") for path in paths)
    for path in paths:
        (copy / path).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(REPO_ROOT / path, copy / path)
    commit(copy, "copy of the bats and Markdown files")

    page = "docs/wiki/FAQ-&-Troubleshooting.md"
    with open(copy / page, "a", encoding="utf-8") as handle:
        handle.write("\nOne more line.\n")
    commit(copy, "wiki")
    names = selected(copy, "HEAD^", "HEAD")

    # The four files that read a wiki page today.
    for reader in ("rkhunter_policy", "rollback_backups", "timer_consolidation", "tui_parity"):
        assert f"tests/bats/{reader}.bats" in names
    # A root test that names only the report of a run (latest.md) stays out,
    # and so does one that names no Markdown file at all.
    assert "tests/bats/report_user_copy.bats" not in names
    assert "tests/bats/ufw_sysctl_baseline.bats" not in names
    assert names == sorted(names)
    assert all((copy / name).is_file() for name in names)
