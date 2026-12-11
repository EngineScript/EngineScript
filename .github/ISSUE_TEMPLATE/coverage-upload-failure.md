---
name: "Coverage Upload Failure"
about: "Automated issue created when the coverage reports could not be sent to Codacy"
title: "Coverage Upload Failure"
labels: bug, tests, coverage, automated
assignees: []
---

## Coverage Upload Failure

The Coverage Upload job of the Control Panel workflow could not send this commit's coverage to Codacy.
The tests and the coverage minimums passed: the job runs only after the Unit Test Coverage and
JavaScript Tests jobs have both succeeded.

**Failure stage:** `{{ env.FAILURE_STAGE }}`

### Details

- **Date:** {{ date | date('YYYY-MM-DD HH:mm:ss') }}
- **Workflow run:** [View the logs]({{ env.WORKFLOW_URL }})

### What the job checks

The job downloads the PHP report (`coverage-php`, `clover.xml`) and the JavaScript report
(`coverage-javascript`, `lcov.info`) that the two test jobs keep, sends each to Codacy as a partial
report, and then tells Codacy that the commit's reports are complete.

### Next steps

1. At `download_coverage_reports`, a report artifact is missing: check the "Keep the PHP coverage
   report" and "Keep the JavaScript coverage report" steps of the two test jobs.
2. At `upload_coverage`, check that the `CODACY_PROJECT_TOKEN` secret holds a current repository API
   token from Codacy (the repository's Settings > API tokens; each one expires within a year), and
   read the step's log for the reporter's error.

### Validation

Run the job again after the fix. Keep its dependency installation and configured rules
unchanged.

---

*This issue was created automatically by the Control Panel workflow.*
