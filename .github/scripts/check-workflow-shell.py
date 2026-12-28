#!/usr/bin/env python3
"""Run ShellCheck on the shell scripts inside the workflows' run: steps."""

# actionlint can do this too, but its ShellCheck pass stalls on the longest workflows, so it is
# turned off there. This script gives ShellCheck one step at a time, which takes seconds.
#
# Needs shellcheck and PyYAML, both installed with the linters in lint-requirements.txt (PyYAML as
# a dependency of yamllint).

from __future__ import annotations

import json
import re
import shutil

# The calls below run ShellCheck with fixed arguments; the scripts are its input, never a command.
import subprocess  # nosec B404
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple

import yaml  # type: ignore[import-untyped]

WORKFLOWS = Path(".github/workflows")
SEVERITY = "warning"
# GitHub fills in ${{ ... }} before the shell starts. Here an expression becomes a plain word, so
# the rules about values that never change would report every comparison with one.
EXPRESSION = re.compile(r"\$\{\{.*?\}\}", re.DOTALL)
CONSTANT_RULES = "SC2043,SC2050,SC2157,SC2194"
# The options GitHub starts each shell with: a step that names bash gets pipefail, others do not.
SHELL_OPTIONS = {"": "set -e", "bash": "set -eo pipefail", "sh": "set -e"}
# One line that ShellCheck must report, so a ShellCheck that checks nothing cannot pass.
CONTROL_SCRIPT = "cd /tmp/$1\n[ $? = 0 ] && ls *.txt | grep -c a\nfor f in $(ls); do rm $f; done\n"
TIMEOUT = 60


class Step(NamedTuple):
    """One run: script; line is the workflow line on which the script's first line stands."""

    path: Path
    line: int
    shell: str
    script: str


class Finding(NamedTuple):
    """One ShellCheck report, at its line in the workflow."""

    path: Path
    line: int
    code: int
    message: str


def main() -> int:
    """Check every workflow and return the exit code."""
    executable = shutil.which("shellcheck")
    if executable is None:
        print("::error::shellcheck is not installed.")
        return 1
    if not shellcheck(executable, "bash", CONTROL_SCRIPT, "style"):
        print("::error::ShellCheck reported nothing for a script with known mistakes.")
        return 1

    paths = sorted([*WORKFLOWS.glob("*.yml"), *WORKFLOWS.glob("*.yaml")])
    steps = [step for path in paths for step in run_steps(path)]
    if not steps:
        print(f"::error::No run: step was found in {WORKFLOWS}.")
        return 1

    with ThreadPoolExecutor() as pool:
        findings = [finding for found in pool.map(lambda step: check(executable, step), steps) for finding in found]
    for finding in findings:
        path = finding.path.as_posix()
        print(f"::error file={path},line={finding.line}::SC{finding.code}: {finding.message} ({path}:{finding.line})")
    print(f"ShellCheck: {len(steps)} run: steps in {len(paths)} workflows, {len(findings)} findings.")
    return 1 if findings else 0


def run_steps(path: Path) -> list[Step]:
    """Read the shell scripts of a workflow, with the line on which each one starts."""
    # The composed nodes keep the line numbers that yaml.safe_load() drops.
    workflow = mapping(yaml.compose(path.read_text(encoding="utf-8"), Loader=yaml.SafeLoader))
    steps = []
    for job_node in mapping(workflow.get("jobs")).values():
        job = mapping(job_node)
        for step_node in job["steps"].value if "steps" in job else []:
            step = mapping(step_node)
            if "run" not in step:
                continue
            shell = text(step.get("shell")) or default_shell(job) or default_shell(workflow)
            if shell not in SHELL_OPTIONS:
                # Another language (python, pwsh) or a command line of its own.
                continue
            run = step["run"]
            # A block (| or >) starts on the line after its marker, which is counted from 0.
            line = run.start_mark.line + (2 if run.style in {"|", ">"} else 1)
            steps.append(Step(path, line, shell, run.value))
    return steps


def mapping(node: yaml.Node | None) -> dict[str, yaml.Node]:
    """Return a mapping node's entries by key; an absent node has none."""
    if not isinstance(node, yaml.MappingNode):
        return {}
    return {key.value: value for key, value in node.value}


def text(node: yaml.Node | None) -> str:
    """Return a scalar node's text; an absent node has none."""
    return node.value.strip() if isinstance(node, yaml.ScalarNode) else ""


def default_shell(level: dict[str, yaml.Node]) -> str:
    """Return the shell that a job's or a workflow's defaults name."""
    return text(mapping(mapping(level.get("defaults")).get("run")).get("shell"))


def check(executable: str, step: Step) -> list[Finding]:
    """Check one step's script and place the reports at their workflow lines."""
    script = EXPRESSION.sub(lambda match: re.sub(r"[^\n]", "_", match.group()), step.script)
    # The options go on a line of their own above the script, which the line numbers leave out.
    options = SHELL_OPTIONS[step.shell]
    reports = shellcheck(executable, step.shell or "bash", f"{options}\n{script}", SEVERITY)
    return [
        Finding(step.path, step.line + int(str(report["line"])) - 2, int(str(report["code"])), str(report["message"]))
        for report in reports
    ]


def shellcheck(executable: str, shell: str, script: str, severity: str) -> list[dict[str, object]]:
    """Return ShellCheck's reports for a script; a run that did not work is an error."""
    result = subprocess.run(  # nosec B603  # nosemgrep
        [
            executable,
            "--norc",
            "--format=json",
            f"--shell={shell}",
            f"--severity={severity}",
            f"--exclude={CONSTANT_RULES}",
            "-",
        ],
        input=script.encode(),
        capture_output=True,
        check=False,
        timeout=TIMEOUT,
    )
    # 0: nothing to report; 1: reports; anything else: ShellCheck itself failed.
    if result.returncode not in {0, 1}:
        raise RuntimeError(f"ShellCheck failed: {result.stderr.decode(errors='replace')}")
    reports: list[dict[str, object]] = json.loads(result.stdout)
    return reports


if __name__ == "__main__":
    sys.exit(main())
