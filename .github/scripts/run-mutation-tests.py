#!/usr/bin/env python3
"""Run the mutation tests (Infection) on a copy of this repository in a sealed container."""

# Infection changes the plugin's PHP and runs it. A changed line can build a wrong path, and then
# the code writes or deletes files there, so it must not run on a developer's own system. The
# container has no network and no access to the computer's files: it gets a copy of the repository
# and gives back only the reports, in coverage/.
#
# Usage: python .github/scripts/run-mutation-tests.py [--changed] [Infection's options]
#   --changed   only the lines that differ from the default branch, uncommitted ones included
# or, with Composer: composer mutation, composer mutation:changed
#
# Needs git, Docker, and the installed Composer packages (vendor/).

from __future__ import annotations

import os
import shutil

# The calls below run git and docker with argument lists, never through a shell.
import subprocess  # nosec B404
import sys
import tarfile
from pathlib import Path

IMAGE = "es-mutation:26.04"
CONTAINER = f"es-mutation-{os.getpid()}"
WORK = "/home/ubuntu/work"
REPORTS = ("infection.log", "infection.html")
# Ubuntu's PHP needs no compiling, so the image is ready in about a minute.
DOCKERFILE = b"""
FROM ubuntu:26.04
RUN apt-get update \\
 && apt-get install -y --no-install-recommends git php-cli php-curl php-gd php-intl php-mbstring \\
      php-mysql php-pcov php-sqlite3 php-xml php-zip unzip zip zstd \\
 && rm -rf /var/lib/apt/lists/*
USER ubuntu
"""
# Reads the copy from standard input, then runs what follows it.
START = f'mkdir {WORK} && cd {WORK} && tar -x && exec "$@"'


def main(arguments: list[str]) -> int:
    """Run Infection in the container and return its exit code."""
    git, docker = shutil.which("git"), shutil.which("docker")
    if git is None or docker is None:
        print("The mutation tests need git and Docker.", file=sys.stderr)
        return 1
    root = Path(output(git, "rev-parse", "--show-toplevel").strip())
    if not (root / "vendor" / "bin" / "infection").is_file():
        print("Infection is not installed: run composer install.", file=sys.stderr)
        return 1

    options = ["--show-mutations=max", "--no-progress"]
    if "--changed" in arguments:
        arguments = [argument for argument in arguments if argument != "--changed"]
        base = output(git, "-C", str(root), "rev-parse", "--abbrev-ref", "origin/HEAD").strip()
        options += ["--git-diff-lines", f"--git-diff-base={base}"]

    if call([docker, "build", "--quiet", "--tag", IMAGE, "-"], DOCKERFILE) != 0:
        print("The image for the mutation tests could not be built. Is Docker running?", file=sys.stderr)
        return 1
    try:
        return run(docker, copied_files(git, root), root, [*options, *arguments])
    finally:
        call([docker, "rm", "--force", "--volumes", CONTAINER])


def copied_files(git: str, root: Path) -> list[Path]:
    """Return what the container gets: the files git knows or would add, the packages, and the history."""
    names = output(git, "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    files = [root / name for name in names.split("\0") if name]
    return [*(path for path in files if path.exists() or path.is_symlink()), root / "vendor", root / ".git"]


def run(docker: str, files: list[Path], root: Path, options: list[str]) -> int:
    """Start the container, send it the copy, and fetch the reports when it has ended."""
    command = [docker, "run", "--interactive", "--init", f"--name={CONTAINER}", "--network=none"]
    command += ["--cap-drop=ALL", "--security-opt=no-new-privileges", "--memory=4g", "--pids-limit=1024"]
    command += [IMAGE, "sh", "-c", START, "sh"]
    command += ["php", "-d", "memory_limit=1G", "vendor/bin/infection", *options]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as process:  # nosec B603  # nosemgrep
        if process.stdin is not None:
            with process.stdin as pipe, tarfile.open(fileobj=pipe, mode="w|") as archive:
                for path in files:
                    archive.add(path, path.relative_to(root).as_posix(), filter=owned_by_user)
        code = process.wait()

    reports = root / "coverage"
    reports.mkdir(exist_ok=True)
    for name in REPORTS:
        call([docker, "cp", f"{CONTAINER}:{WORK}/coverage/{name}", str(reports / name)])
    return code


def owned_by_user(entry: tarfile.TarInfo) -> tarfile.TarInfo:
    """Give a copied file to the container's user, with ordinary permissions."""
    entry.uid = entry.gid = 1000
    entry.uname = entry.gname = ""
    entry.mode = 0o755 if entry.isdir() or entry.mode & 0o100 else 0o644
    return entry


def output(*command: str) -> str:
    """Return what a command prints; a command that fails ends the script."""
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, encoding="utf-8").stdout  # nosec B603  # nosemgrep


def call(command: list[str], data: bytes = b"") -> int:
    """Run a command without its normal output and return its exit code."""
    return subprocess.run(command, check=False, input=data, stdout=subprocess.DEVNULL).returncode  # nosec B603  # nosemgrep


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
