"""Which bats files one part of a split CI run executes (tests/split-bats-files.sh).

The bats suite takes about a quarter of an hour on one runner, nearly all of
it in the tests that run the provisioning scripts as root. Those tests change
the system they run on, so they cannot run side by side on one machine; the
CI workflow runs the suite in several jobs instead, each on a runner of its
own, and asks tests/split-bats-files.sh which files a job runs.

The rule, as these tests pin it:

- the list is what tests/select-bats-files.sh printed: a bats file, or a
  directory that stands for the *.bats files directly in it;
- every file of the list is in exactly one part, whatever the number of
  parts and the order of the list: a file that no part runs would be tests
  that silently do not run;
- the files are dealt largest first (size in bytes, then path), each to the
  part that holds the fewest bytes so far, the lowest-numbered of several:
  no two parts differ by more than the largest file, and the same checkout
  gives the same parts on every runner;
- a path that is neither a file nor a directory stops the split, with no
  output for any part.

The last test binds the workflow: it takes the part and the number of parts
from the matrix itself, so the two cannot drift apart.
"""

import os
import re
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
SPLIT = REPO_ROOT / "tests" / "split-bats-files.sh"
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "ci.yml"

ENV = {"PATH": os.environ["PATH"], "LC_ALL": "C.UTF-8"}

# Name and size in bytes of the files of the small suite.
SUITE = {
    "audit.bats": 900,
    "backup.bats": 40,
    "common.bats": 3,
    "daemon.bats": 700,
    "firewall.bats": 1200,
    "harden.bats": 5000,
    "plan.bats": 310,
    "profiles.bats": 310,
    "rollback.bats": 0,
    "ssh.bats": 2600,
    "timer.bats": 75,
}


def run_split(cwd, arguments, listing):
    return subprocess.run(
        ["bash", str(SPLIT), *[str(argument) for argument in arguments]],
        input=listing, cwd=cwd, capture_output=True, text=True, env=ENV, timeout=60,
    )


def part(cwd, number, parts, listing):
    done = run_split(cwd, [number, parts], listing)
    assert done.returncode == 0, done.stderr
    return done.stdout.splitlines()


def all_parts(cwd, parts, listing):
    return [part(cwd, number, parts, listing) for number in range(1, parts + 1)]


def put(root, path, size):
    target = root / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(b"#" * size)


def size_of(root, files):
    return sum((root / file).stat().st_size for file in files)


@pytest.fixture
def suite(tmp_path):
    for name, size in SUITE.items():
        put(tmp_path, f"tests/bats/{name}", size)
    return tmp_path


SUITE_FILES = sorted(f"tests/bats/{name}" for name in SUITE)


# --- every file is in exactly one part ----------------------------------------

@pytest.mark.parametrize("parts", [1, 2, 3, 4, 5, 6, 11, 12])
def test_every_file_of_the_directory_is_in_exactly_one_part(suite, parts):
    dealt = [file for files in all_parts(suite, parts, "tests/bats\n") for file in files]
    assert sorted(dealt) == SUITE_FILES


def test_one_part_is_the_whole_list(suite):
    assert part(suite, 1, 1, "tests/bats\n") == SUITE_FILES


def test_a_part_lists_its_files_in_path_order(suite):
    for files in all_parts(suite, 3, "tests/bats\n"):
        assert files == sorted(files)


def test_named_files_are_split_like_the_files_of_a_directory(suite):
    listing = "tests/bats/ssh.bats\ntests/bats/audit.bats\ntests/bats/timer.bats\n"
    assert all_parts(suite, 2, listing) == [
        ["tests/bats/ssh.bats"],
        ["tests/bats/audit.bats", "tests/bats/timer.bats"],
    ]


def test_more_parts_than_files_leave_parts_without_a_file(suite):
    listing = "tests/bats/ssh.bats\ntests/bats/audit.bats\n"
    assert all_parts(suite, 4, listing) == [
        ["tests/bats/ssh.bats"], ["tests/bats/audit.bats"], [], [],
    ]


@pytest.mark.parametrize("listing", ["", "\n", "\n\n"], ids=["empty", "one-empty-line", "empty-lines"])
def test_an_empty_list_gives_every_part_nothing(suite, listing):
    for number in (1, 2, 3):
        done = run_split(suite, [number, 3], listing)
        assert (done.returncode, done.stdout) == (0, "")


def test_a_list_without_a_final_newline_keeps_its_last_path(suite):
    assert part(suite, 1, 1, "tests/bats/ssh.bats\ntests/bats/audit.bats") == [
        "tests/bats/audit.bats", "tests/bats/ssh.bats",
    ]


def test_a_path_named_twice_runs_once(suite):
    listing = "tests/bats\ntests/bats/ssh.bats\ntests/bats/ssh.bats\ntests/bats/\n"
    dealt = [file for files in all_parts(suite, 3, listing) for file in files]
    assert sorted(dealt) == SUITE_FILES


def test_a_file_name_with_a_space_stays_one_file(tmp_path):
    put(tmp_path, "tests/bats/two words.bats", 10)
    put(tmp_path, "tests/bats/one.bats", 20)
    assert all_parts(tmp_path, 2, "tests/bats\n") == [
        ["tests/bats/one.bats"], ["tests/bats/two words.bats"],
    ]


# --- what a directory stands for ----------------------------------------------

def test_a_directory_stands_for_the_bats_files_directly_in_it(tmp_path):
    put(tmp_path, "tests/bats/one.bats", 10)
    put(tmp_path, "tests/bats/two.bats", 10)
    put(tmp_path, "tests/bats/helper.bash", 10)
    put(tmp_path, "tests/bats/notes.txt", 10)
    put(tmp_path, "tests/bats/one.bats.orig", 10)
    put(tmp_path, "tests/bats/fixtures/inner.bats", 10)
    # A directory whose name ends in .bats is no bats file.
    (tmp_path / "tests/bats/folder.bats").mkdir()
    assert part(tmp_path, 1, 1, "tests/bats\n") == ["tests/bats/one.bats", "tests/bats/two.bats"]


def test_a_directory_without_a_bats_file_gives_nothing(tmp_path):
    put(tmp_path, "tests/bats/notes.txt", 10)
    done = run_split(tmp_path, [1, 2], "tests/bats\n")
    assert (done.returncode, done.stdout) == (0, "")


# --- how the files are dealt --------------------------------------------------

def test_the_largest_files_go_to_different_parts(tmp_path):
    for name, size in {"huge": 100, "large": 90, "small": 10, "tiny": 5}.items():
        put(tmp_path, f"tests/bats/{name}.bats", size)
    # huge to part 1, large to part 2, small to part 2 (90 against 100), tiny
    # to part 1: both hold 100 then, and the lower number takes it.
    assert all_parts(tmp_path, 2, "tests/bats\n") == [
        ["tests/bats/huge.bats", "tests/bats/tiny.bats"],
        ["tests/bats/large.bats", "tests/bats/small.bats"],
    ]


def test_files_of_one_size_are_dealt_in_path_order(tmp_path):
    for name in "dcba":
        put(tmp_path, f"tests/bats/{name}.bats", 50)
    assert all_parts(tmp_path, 2, "tests/bats\n") == [
        ["tests/bats/a.bats", "tests/bats/c.bats"],
        ["tests/bats/b.bats", "tests/bats/d.bats"],
    ]


@pytest.mark.parametrize("parts", [2, 3, 4, 5, 6])
def test_no_two_parts_differ_by_more_than_the_largest_file(suite, parts):
    sizes = [size_of(suite, files) for files in all_parts(suite, parts, "tests/bats\n")]
    assert max(sizes) - min(sizes) <= max(SUITE.values())


def test_the_order_of_the_list_does_not_change_the_parts(suite):
    forward = "".join(f"{file}\n" for file in SUITE_FILES)
    backward = "".join(f"{file}\n" for file in reversed(SUITE_FILES))
    expected = all_parts(suite, 4, "tests/bats\n")
    assert all_parts(suite, 4, forward) == expected
    assert all_parts(suite, 4, backward) == expected


# --- what stops the split -----------------------------------------------------

@pytest.mark.parametrize("listing", [
    "tests/bats/missing.bats\n",
    "tests/bats\ntests/bats/missing.bats\n",
    "tests/bats/missing.bats\ntests/bats\n",
    "no-such-directory\n",
])
def test_a_path_that_is_no_file_and_no_directory_stops_every_part(suite, listing):
    for number in (1, 2):
        done = run_split(suite, [number, 2], listing)
        assert (done.returncode, done.stdout) == (1, "")
        assert "is neither a file nor a directory" in done.stderr


@pytest.mark.parametrize("arguments", [
    [],
    ["1"],
    ["1", "2", "3"],
    ["0", "4"],
    ["5", "4"],
    ["1", "0"],
    ["x", "4"],
    ["1", "x"],
    ["-1", "4"],
    ["+1", "4"],
    ["01", "4"],
    ["1", "04"],
    ["", "4"],
    ["1", ""],
    ["1 ", "4"],
    ["1", "4000"],
    ["99999999999999999999", "99999999999999999999"],
], ids=lambda arguments: " ".join(repr(a) for a in arguments) or "none")
def test_a_wrong_call_is_a_usage_error(suite, arguments):
    done = run_split(suite, arguments, "tests/bats\n")
    assert (done.returncode, done.stdout) == (2, "")
    assert "usage:" in done.stderr


# --- this repository ----------------------------------------------------------

@pytest.mark.parametrize("parts", [2, 4, 6])
def test_every_bats_file_of_this_repository_is_in_exactly_one_part(parts):
    expected = sorted(
        f"tests/bats/{path.name}" for path in (REPO_ROOT / "tests" / "bats").glob("*.bats") if path.is_file()
    )
    assert len(expected) > 60
    every = all_parts(REPO_ROOT, parts, "tests/bats\n")
    assert sorted(file for files in every for file in files) == expected
    sizes = [size_of(REPO_ROOT, files) for files in every]
    largest = max((REPO_ROOT / file).stat().st_size for file in expected)
    assert max(sizes) - min(sizes) <= largest


def test_the_workflow_takes_part_and_number_of_parts_from_the_matrix_itself():
    # strategy.job-index runs from 0 to strategy.job-total - 1 whatever the
    # matrix lists, so every part has a job. A part number or a number of
    # parts written out beside the matrix could name a part no job runs.
    workflow = WORKFLOW.read_text(encoding="utf-8")
    assert "PART_INDEX: ${{ strategy.job-index }}" in workflow
    assert "PARTS: ${{ strategy.job-total }}" in workflow
    assert 'bash tests/split-bats-files.sh "$((PART_INDEX + 1))" "$PARTS"' in workflow
    assert not re.search(r'split-bats-files\.sh\s+"?\d', workflow)
