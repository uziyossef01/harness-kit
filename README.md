# Harness Kit for Claude Code

[![test](https://github.com/uziyossef01/harness-kit/actions/workflows/test.yml/badge.svg)](https://github.com/uziyossef01/harness-kit/actions/workflows/test.yml)

**The agent writes and checks the change. You approve and apply it.**

A line in `CLAUDE.md` is a polite request. This kit adds two real checks to Claude Code:

- **`guard.sh`** blocks destructive commands, such as `terraform destroy`, before they run.
- **`verify.sh`** sends the agent back to work when it says "done" but your tests or Terraform plan fail.

## Install (once per repo)

You need `git`, `jq` and [Claude Code](https://code.claude.com/docs).

1. Download [`install.sh`](install.sh) and read it.
2. From the root of the repo you want to protect, run `bash install.sh`. Every line should say `ok`.
3. Commit `.claude/` and restart Claude Code.

That's it. Both checks now run by themselves. Your existing `.claude/settings.json` is kept and merged.

## Daily use

1. **Ask as usual.** "Increase the staging database size and open a PR."
2. **The agent works.** When it tries to finish, your checks run. If something fails, or the plan would delete a resource, it goes back and fixes it.
3. **You review the PR**, including the plan.
4. **You apply**, in your own terminal outside Claude Code or in your existing pipeline after merge:

   ```bash
   terraform apply    # read the plan, then type yes
   ```

The block covers only commands the agent runs. Your terminal and your pipeline work as before.

## What is blocked and what is checked

| Blocked for the agent | Checked before "done" |
| --- | --- |
| `apply` and `destroy` in Terraform, OpenTofu, Terragrunt, Pulumi, CDK | Terraform or OpenTofu: `fmt`, `validate`, `plan` |
| `kubectl delete`, `kubectl drain`, `helm uninstall` | npm: `lint`, `typecheck`, `test`, if defined |
| Delete commands in the AWS, Azure and GCP CLIs | Go: `go test ./...` |
| `git push --force` | Python: `pytest` |
| Edits to the hooks and to Claude Code settings | |

**Not blocked:** `kubectl apply` and `helm upgrade`. Claude Code's normal permission prompts still cover those.

If nothing changed since the session started, no checks run, so asking a question stays fast.

## Common changes

| I want to | Do this |
| --- | --- |
| Allow a deletion I planned | Start with `ALLOW_DESTROY=1 claude`, and add the label `allow-destroy` to the PR if you use the CI workflow below. You still apply it yourself. |
| Work without cloud credentials | Start with `NO_PLAN=1 claude`. `fmt` and `validate` still run. |
| Add my own check | Put `check "name" your-command` next to the others in `.claude/hooks/verify.sh`. |
| Choose Terraform folders | Set `TF_ROOTS` at the top of `verify.sh`. By default, it finds folders with a `backend` or `cloud` block. |
| Let the agent apply to staging | Delete `apply\|` from the `terraform` line in `guard.sh`. Do this only if its credentials reach staging and nothing else. |

## Two more steps for real protection

Hooks are a seatbelt, not a wall. They can't see a deletion hidden in a script, a Makefile or an MCP tool, and Claude Code lets the agent finish after 8 blocks in a row. So add:

**1. The same check in CI.** Then mark the job as required in branch protection, so broken work can't merge.

```yaml
name: verify
on:
  pull_request:
    types: [opened, synchronize, reopened, labeled, unlabeled]
jobs:
  verify:
    runs-on: ubuntu-latest
    env:
      ALLOW_DESTROY: ${{ contains(github.event.pull_request.labels.*.name, 'allow-destroy') && '1' || '' }}
    steps:
      - uses: actions/checkout@v7
      - uses: hashicorp/setup-terraform@v4
        with:
          terraform_wrapper: false   # verify.sh needs Terraform's raw output
      # Add your own setup here: read-only cloud login, terraform init, npm ci
      - run: .claude/hooks/verify.sh
```

**2. Read-only credentials for the agent.** This is the wall. Without delete permission, the agent's credentials can't delete anything, whatever it tries. On AWS, start from the managed `ReadOnlyAccess` policy and remove access to sensitive data. On Kubernetes, bind the built-in `view` role.

## Good to know

- The guard reads command text, so it can block a harmless command that only mentions `terraform destroy`, such as a commit message.
- Every push runs the [test suite](tests/test.sh) on Linux and macOS with real Terraform. To run it yourself: `bash tests/test.sh`.
- To uninstall, delete `guard.sh` and `verify.sh` from `.claude/hooks/` and their entries from `.claude/settings.json`.

The [2-page guide](harness-engineering-guide.pdf) explains the reasoning and lists the sources. Licensed under [MIT](LICENSE).
