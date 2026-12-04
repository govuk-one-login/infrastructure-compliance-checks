# infrastructure-compliance-checks
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

The Security Checks repository holds a suite of custom policies designed to enforce security and compliance standards for application teams deploying through DevPlatform's Secure Pipelines.

The policies are written as [Checkov](https://www.checkov.io/) custom checks and are published as a reusable GitHub composite action so that any application repository can scan its own CloudFormation/SAM templates against them.

## What the action does

`actions/custom-checkov-policies` runs a Checkov scan of your templates using both the standard Checkov rule set and the custom DevPlatform checks in [`src/checks`](src/checks). In a single job step it:

1. Works out which `*.yaml` and `*.yml` files changed on the branch (`git diff --name-only origin/main...HEAD`) so only modified templates are scanned, excluding any files under `.github/`.
2. Installs Checkov on Python 3.12.
3. Runs Checkov against the changed files with custom DevPlatform checks, writing results to the console and to a uniquely named SARIF file.
4. Uploads `results-${{ github.run_id }}.sarif` to GitHub code scanning under the category `infrastructure-compliance-checks`. This runs on success or failure, so findings are always published.

A policy failure **fails the step and the pull request check**. Findings are printed in the job log and also appear in the repository's **Security → Code scanning** tab, annotated against the offending lines. To ship a template that a check flags, either fix the template or add a Checkov [inline suppression](https://www.checkov.io/2.Basics/). Teams should get security to review and sign off any inline suppressions (or [metadata](https://www.checkov.io/2.Basics/Suppressing%20and%20Skipping%20Policies.html#cloudformation-metadata)).

## Usage

Add the action as a step in an existing job that has already checked out your repository:

```yaml
jobs:
  pre-merge-checks:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      security-events: write # required to upload the SARIF results
      actions: read          # recommended so the OSV-Scanner SARIF upload works
    steps:
      - name: Checkout
        uses: actions/checkout@v7
        with:
          fetch-depth: 0 # required so the action can diff against origin/main

      - name: Security checks
        uses: govuk-one-login/infrastructure-compliance-checks/actions/custom-checkov-policies@123456789ghsha # v1
        with:
          framework: cloudformation
```

### Inputs

| Input       | Required | Default          | Description                                                                                                     |
|-------------|----------|------------------|-----------------------------------------------------------------------------------------------------------------|
| `framework` | No       | `cloudformation` | The Checkov framework that matches your template type (e.g. `cloudformation` for SAM/CloudFormation templates). |
| `pull-repository` | No  | `false`          | Whether the action should checkout the calling repository before scanning. |

### Prerequisites

* `fetch-depth: 0` (or a fetch of `main`) is needed, otherwise the changed-files diff against `origin/main` cannot be resolved.
* `security-events: write` is needed for the SARIF upload. Without it the upload step fails even though the scan itself succeeded.

## Local development

```bash
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python -m pytest test/ -v
```

Each check lives in `src/checks` with shared template-parsing logic in `src/checks/helpers.py`. Tests live in `test/<check>/` with pass/fail CloudFormation fixtures under `fixtures/`; add a fixture per scenario and assert the expected `CheckResult`. To reproduce what the action runs, scan a template locally with:

```bash
checkov -f path/to/template.yaml \
  --framework cloudformation \
  --external-checks-dir src/checks/
```

## Deprecated Lambda runtimes

The action also runs [cfn-lint](https://github.com/aws-cloudformation/cfn-lint)'s deprecated runtime rules (`E2531`, `W2531`, `E2533`) over every CloudFormation/SAM template in the repository, including runtimes set under SAM `Globals`. The step fails if any Lambda function uses a runtime AWS has already deprecated, and the log says which runtime to move to:

```
W2531 Runtime 'python3.8' was deprecated on '2024-10-14'. Creation was disabled on '2027-07-29' and update on '2027-08-31'. Please consider updating to 'python3.14'
template.yaml:7:7
```

Only these rules run, so other cfn-lint findings don't affect the check. AWS maintains the deprecation dates in cfn-lint, so keep the pinned `cfn-lint` version in the action up to date to pick up new deprecations.

## End-of-life Python versions

[`.github/scripts/check-python-eol.sh`](.github/scripts/check-python-eol.sh) checks every `python-version:` value in the repository's workflows and composite actions (`action.yml`/`action.yaml`) against [endoflife.date](https://endoflife.date/python). The step fails if a version has passed its end-of-life date, and annotates the line with the version to move to:

```
Error: Python 3.8 reached end of life on 2024-10-07. Upgrade to 3.15.
```

Every version on the line is checked, so matrix lists such as `python-version: ["3.9", "3.13"]` are covered. Values that aren't a plain version are skipped: `3.x`, `${{ matrix.* }}` and `python-version-file`. To fix a finding, upgrade to a supported version.

## OSV-Scanner SCA (dependency CVEs)

The `custom-checkov-policies` action validates *configuration*; it does not tell
you whether a dependency you use has a known **CVE** - Checkov's native SCA
needs a commercial Prisma Cloud licence. The action therefore also runs
[OSV-Scanner](https://google.github.io/osv-scanner/) (free, open source), which
matches the dependency versions in your lockfiles against the
[OSV.dev](https://osv.dev) database. Every repository that uses the action gets
both the IaC policy checks and the CVE scan from the single step shown in
[Usage](#usage) above - there is no extra workflow to add.

### What the SCA step does

After the Checkov scan, the action:

1. Runs OSV-Scanner over the whole repository's dependency lockfiles and manifests
   (for example `package-lock.json`, `requirements.txt` and `poetry.lock`). It
   does not check GitHub Actions versions, container images or runtime versions.
2. Writes a SARIF report and uploads it to **Security -> Code scanning** under the
   category `infrastructure-compliance-checks-sca`.
3. Fails the step - and therefore the pull request check - if any known
   vulnerability is found, the same gating behaviour as the Checkov policies.

Unlike the Checkov scan (which only looks at changed templates), the SCA step runs
on every invocation, because a CVE can be disclosed against a dependency that no
pull request touched. The calling job must grant `actions: read` in addition to
`security-events: write` (both shown in [Usage](#usage)).

### Resolving and suppressing findings

To clear a finding, upgrade to the fixed version shown in the alert. If you must
ship a dependency a scan flags (e.g. no fix exists yet), add a time-boxed
suppression to an `osv-scanner.toml` in your repository root; the action passes it
to OSV-Scanner automatically. Copy
[`examples/osv-scanner.toml`](examples/osv-scanner.toml) as a starting point:

```toml
[[IgnoredVulns]]
id = "GHSA-xxxx-xxxx-xxxx"
ignoreUntil = 2027-01-01   # forces re-review; suppressions should not be permanent
reason = "No fixed release yet; not reachable from our code. Sign-off: <name>, <date>."
```

Every suppression needs a reason and should carry an expiry, and security should
review and sign off each entry - the same expectation as Checkov inline
suppressions.
