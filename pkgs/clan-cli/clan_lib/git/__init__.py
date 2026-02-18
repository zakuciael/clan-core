import logging
import os
from pathlib import Path

from clan_lib.cmd import Log, RunOpts, run
from clan_lib.errors import ClanError
from clan_lib.locked_open import locked_open
from clan_lib.nix import nix_shell

log = logging.getLogger(__name__)


def _resolve_git_dir(flake_dir: Path) -> Path:
    dotgit = flake_dir / ".git"
    if dotgit.is_file():
        actual_git_dir = dotgit.read_text().strip()
        if not actual_git_dir.startswith("gitdir: "):
            msg = f"Invalid .git file: {actual_git_dir}"
            raise ClanError(msg)
        return flake_dir / actual_git_dir[len("gitdir: ") :]
    return dotgit


def commit_file(
    file_path: Path,
    flake_dir: Path,
    commit_message: str | None = None,
) -> None:
    """Commit a file to a git repository.

    :param file_path: The path to the file to commit.
    :param flake_dir: The path to the git repository.
    :param commit_message: The commit message.
    :raises ClanError: If the file is not in the git repository.
    """
    commit_files([file_path], flake_dir, commit_message)


def _validate_file_paths(file_paths: list[Path], flake_dir: Path) -> None:
    for file_path in file_paths:
        if not Path(file_path).resolve().is_relative_to(flake_dir.resolve()):
            msg = f"File {file_path} is not in the git repository {flake_dir}"
            raise ClanError(msg)


def _track_files_in_git(flake_dir: Path, file_paths: list[Path]) -> None:
    """Track files in the git index without staging content or committing.

    Uses git add --intent-to-add so that files are visible to git ls-files
    (and therefore to Nix) without staging their content.
    """
    real_git_dir = _resolve_git_dir(flake_dir)
    with locked_open(real_git_dir / "clan.lock", "w+"):
        existing = [p for p in file_paths if p.exists()]
        if not existing:
            return
        cmd = nix_shell(
            ["git"],
            ["git", "-C", str(flake_dir), "add", "--intent-to-add", "--"]
            + [str(p) for p in existing],
        )
        run(
            cmd,
            RunOpts(
                log=Log.BOTH,
                error_msg="Failed to track files in git index",
            ),
        )
        for file_path in existing:
            relative_path = file_path.relative_to(flake_dir)
            log.debug(f"Tracking {relative_path} in git index")


# generic vcs agnostic commit function
def commit_files(
    file_paths: list[Path],
    flake_dir: Path,
    commit_message: str | None = None,
) -> None:
    if not file_paths:
        return
    _validate_file_paths(file_paths, flake_dir)
    if not (flake_dir / ".git").exists():
        return

    if os.environ.get("CLAN_NO_COMMIT", None):
        _track_files_in_git(flake_dir, file_paths)
        return

    # generate commit message if not provided
    if commit_message is None:
        commit_message = ""
        for file_path in file_paths:
            # ensure that mentioned file path is relative to repo
            commit_message += f"Add {file_path.relative_to(flake_dir)}"
    _commit_file_to_git(flake_dir, file_paths, commit_message)


def _commit_file_to_git(
    flake_dir: Path,
    file_paths: list[Path],
    commit_message: str,
) -> None:
    """Commit a file to a git repository.

    :param flake_dir: The path to the git repository.
    :param file_path: The path to the file to commit.
    :param commit_message: The commit message.
    :raises ClanError: If the file is not in the git repository.
    """
    real_git_dir = _resolve_git_dir(flake_dir)

    with locked_open(real_git_dir / "clan.lock", "w+"):
        for file_path in file_paths:
            cmd = nix_shell(
                ["git"],
                ["git", "-C", str(flake_dir), "add", "--", str(file_path)],
            )

            run(
                cmd,
                RunOpts(
                    log=Log.BOTH,
                    error_msg=f"Failed to add {file_path} file to git index",
                ),
            )

            relative_path = file_path.relative_to(flake_dir)
            log.debug(f"Adding {relative_path} to git")

        # check if there is a diff
        cmd = nix_shell(
            ["git"],
            ["git", "-C", str(flake_dir), "diff", "--cached", "--exit-code", "--"]
            + [str(file_path) for file_path in file_paths],
        )
        result = run(cmd, RunOpts(check=False, cwd=flake_dir))
        # if there is no diff, return
        if result.returncode == 0:
            return

        # commit only that file
        cmd = nix_shell(
            ["git"],
            [
                "git",
                "-C",
                str(flake_dir),
                "commit",
                "-m",
                commit_message,
                "--no-verify",  # dont run pre-commit hooks
            ]
            + [str(file_path) for file_path in file_paths],
        )

        run(
            cmd,
            RunOpts(
                error_msg=f"Failed to commit {file_paths} to git repository {flake_dir}",
            ),
        )

        # Provide user feedback about successful commit
        if len(file_paths) == 1:
            relative_path = file_paths[0].relative_to(flake_dir)
            log.info(f"Committed {relative_path} to git")
        else:
            relative_paths = [
                file_path.relative_to(flake_dir) for file_path in file_paths
            ]
            files_str = ", ".join(str(path) for path in relative_paths)
            log.info(f"Committed {len(file_paths)} files to git: {files_str}")
