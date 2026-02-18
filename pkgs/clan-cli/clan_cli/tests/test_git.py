import subprocess
import tempfile
from pathlib import Path

import pytest
from clan_lib import git
from clan_lib.errors import ClanError


def test_commit_file(git_repo: Path) -> None:
    # create a file in the git repo
    (git_repo / "test.txt").touch()
    # commit the file
    git.commit_file((git_repo / "test.txt"), git_repo, "test commit")
    # check that the repo directory does in fact contain the file
    assert (git_repo / "test.txt").exists()
    # check that the working tree is clean
    assert not subprocess.check_output(["git", "status", "--porcelain"], cwd=git_repo)
    # check that the latest commit message is correct
    assert (
        subprocess.check_output(
            ["git", "log", "-1", "--pretty=%B"],
            cwd=git_repo,
        ).decode("utf-8")
        == "test commit\n\n"
    )


def test_commit_file_outside_git_raises_error(git_repo: Path) -> None:
    # create a file outside the git (a temporary file)
    with tempfile.NamedTemporaryFile() as tmp, pytest.raises(ClanError):
        # this should not fail but skip the commit
        git.commit_file(Path(tmp.name), git_repo, "test commit")


def test_commit_file_not_existing_raises_error(git_repo: Path) -> None:
    # commit a file that does not exist
    with pytest.raises(ClanError):
        git.commit_file(Path("test.txt"), git_repo, "test commit")


def test_no_commit_tracks_new_file(
    git_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (git_repo / "init.txt").touch()
    subprocess.run(["git", "add", "."], cwd=git_repo, check=True)
    subprocess.run(["git", "commit", "-m", "init"], cwd=git_repo, check=True)

    monkeypatch.setenv("CLAN_NO_COMMIT", "1")
    (git_repo / "tracked.txt").write_text("hello")
    git.commit_file(git_repo / "tracked.txt", git_repo, "should not commit")

    ls_output = subprocess.check_output(["git", "ls-files"], cwd=git_repo).decode()
    assert "tracked.txt" in ls_output, "file should be visible to git ls-files"

    log_count = (
        subprocess.check_output(["git", "rev-list", "--count", "HEAD"], cwd=git_repo)
        .decode()
        .strip()
    )
    assert log_count == "1", "no new commit should have been created"

    staged = subprocess.check_output(
        ["git", "diff", "--cached", "--name-only"], cwd=git_repo
    ).decode()
    assert "tracked.txt" not in staged, "content should not be fully staged"


def test_no_commit_skips_deleted_files(
    git_repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (git_repo / "to_delete.txt").write_text("bye")
    subprocess.run(["git", "add", "."], cwd=git_repo, check=True)
    subprocess.run(["git", "commit", "-m", "init"], cwd=git_repo, check=True)

    monkeypatch.setenv("CLAN_NO_COMMIT", "1")
    (git_repo / "to_delete.txt").unlink()
    git.commit_file(git_repo / "to_delete.txt", git_repo, "delete")

    log_count = (
        subprocess.check_output(["git", "rev-list", "--count", "HEAD"], cwd=git_repo)
        .decode()
        .strip()
    )
    assert log_count == "1", "no new commit should have been created"


def test_no_commit_unset_still_commits(git_repo: Path) -> None:
    (git_repo / "test.txt").touch()
    git.commit_file(git_repo / "test.txt", git_repo, "committed")
    assert not subprocess.check_output(
        ["git", "status", "--porcelain"], cwd=git_repo
    ), "working tree should be clean"
    log_msg = (
        subprocess.check_output(["git", "log", "-1", "--pretty=%B"], cwd=git_repo)
        .decode()
        .strip()
    )
    assert log_msg == "committed"


def test_clan_flake_in_subdir(git_repo: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    # create a clan_flake subdirectory
    (git_repo / "clan_flake").mkdir()
    # create a .clan-flake file
    (git_repo / "clan_flake" / ".clan-flake").touch()
    # change to the clan_flake subdirectory
    monkeypatch.chdir(git_repo / "clan_flake")
    # commit files to git
    subprocess.run(["git", "add", "."], cwd=git_repo, check=True)
    subprocess.run(["git", "commit", "-m", "init"], cwd=git_repo, check=True)
    # add a new file under ./clan_flake
    (git_repo / "clan_flake" / "test.txt").touch()
    # commit the file
    git.commit_file(git_repo / "clan_flake" / "test.txt", git_repo, "test commit")
    # check that the repo directory does in fact contain the file
    assert (git_repo / "clan_flake" / "test.txt").exists()
    # check that the working tree is clean
    assert not subprocess.check_output(["git", "status", "--porcelain"], cwd=git_repo)
    # check that the latest commit message is correct
    assert (
        subprocess.check_output(
            ["git", "log", "-1", "--pretty=%B"],
            cwd=git_repo,
        ).decode("utf-8")
        == "test commit\n\n"
    )
