# Harness Kit for Claude Code

**Stop your AI agent from breaking infrastructure or saying "done" on broken work.**

A line in `CLAUDE.md` is a polite request. This kit adds real checks: one hook blocks destructive commands before they run, and another sends the agent back to work while your tests or Terraform plan fail.

## Install

You need `git`, `jq` and [Claude Code](https://code.claude.com/docs). Download [`install.sh`](install.sh), read it, then run it from the root of your repo:

```bash
bash install.sh
```

It merges into your existing `.claude/settings.json` and tests the guard without executing anything. Every line should say `ok`. Then commit `.claude/` and restart Claude Code.

## What happens next

| When the agent tries to | This happens |
| --- | --- |
| Destroy or apply | Blocked: `terraform`, `tofu`, `terragrunt`, `pulumi` and `cdk` apply and destroy, `kubectl delete`, `helm uninstall`, AWS, Azure and GCP deletes, `git push --force`. Also inside `bash -c "..."`. |
| Say "done" | Runs what your repo has: Terraform fmt, validate and plan; npm lint, typecheck and test; Go tests; pytest. If something fails, or the plan deletes or replaces a resource, the agent gets the error and keeps working. |
| Switch the guard off | Its edits to the hooks and settings are denied. |
| Just answer a question | Nothing changed in the repo, so no checks run. |

## Three layers, weakest to strongest

| Layer | What it does | Setup |
| --- | --- | --- |
| 1. Hooks | Block destructive commands and send unfinished work back | This kit |
| 2. CI | Runs the same `verify.sh`, so broken work can't merge | One line, below |
| 3. Cloud permissions | Without delete permission, the agent's credentials can't delete | Read-only role, below |

**CI.** Add this after your usual setup steps (dependencies, `terraform init`), then mark the job as required in branch protection:

```yaml
- run: .claude/hooks/verify.sh
```

**Permissions.** This is the real wall. Give the agent its own read-only credentials, never yours. It opens a PR with a plan, and a human applies it.

## Customize

- **Add a check:** put `check "name" your-command` next to the others in `.claude/hooks/verify.sh`.
- **Choose Terraform folders:** set `TF_ROOTS` at the top of `verify.sh`. By default it finds them for you.
- **Allow an intended deletion in a plan:** a human starts the session with `ALLOW_DESTROY=1 claude`.

## Limits

- The guard reads command text. It can't see a deletion hidden in a script, a Makefile or an MCP tool, and it can block a harmless command that only mentions `terraform destroy`.
- Claude Code ends the turn after 8 straight blocks, even if checks still fail. That is why the CI step matters.
- Tested on Linux with Claude Code 2.1.358 and OpenTofu 1.10.6.

## Uninstall

Delete `guard.sh` and `verify.sh` from `.claude/hooks/`, and remove their entries from `.claude/settings.json`.

## Read more

The [2-page guide](harness-engineering-guide.pdf) covers the reasoning and the sources.
