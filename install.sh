#!/usr/bin/env bash
# Harness kit for Claude Code. Run once inside the git repo you want to protect:
#   bash install.sh
# Adds .claude/hooks/guard.sh, .claude/hooks/verify.sh and .claude/settings.json,
# then tests them. Safe to run again. Existing files are kept as *.bak.
set -euo pipefail
main() {   # a download that is cut off runs nothing
command -v jq >/dev/null || { echo "Install jq first (brew install jq / apt install jq)"; exit 1; }
root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "Run this inside a git repo"; exit 1; }
cd "$root"; mkdir -p .claude/hooks
H=.claude/hooks; C=.claude/settings.json
[ ! -f $C ] || jq empty $C || { echo "$C is not valid JSON. Fix it and run again."; exit 1; }
for f in $H/guard.sh $H/verify.sh $C; do [ ! -f $f ] || cp $f $f.old; done

cat > $H/guard.sh <<'GUARD'
#!/usr/bin/env bash
# Blocks destructive commands before Claude Code runs them. Exit 2 = blocked.
set -o pipefail
deny() { echo "Blocked by guard.sh: $1. Do not work around it; ask a human." >&2; exit 2; }
command -v jq >/dev/null || deny "jq is not installed"
cmd=$(jq -r '.tool_input.command // ""' | tr '\n' ' ') || deny "unreadable input"

# block TOOLS VERBS: the verb may come after flags, inside bash -c, or after a full path
S='(^|[^[:alnum:]_.-])'; E='([^[:alnum:]_./-]|$)'; X='([^;&|]*[[:space:]])?'
block() { ! grep -Eq -- "$S($1)$E$X($2)$E" <<<"$cmd" || deny "destructive ${1%%|*} command"; }

block 'terraform|tofu|terragrunt|pulumi|cdk' 'apply|-{0,2}destroy|state +(rm|push)'
block 'kubectl|oc|helm|eksctl|gcloud|az'     'delete|uninstall|drain'
block 'aws' '(batch-)?(delete|terminate|purge)-[a-z-]+|schedule-key-deletion|s3 +(rm|rb)|--delete'
block 'git' "push +$X(--force[a-z-]*|-f|[+][^ ]+)"
exit 0
GUARD

cat > $H/verify.sh <<'VERIFY'
#!/usr/bin/env bash
# Runs when Claude tries to finish, and in CI. Exit 2 = not done, keep working.
set -uo pipefail
TF_ROOTS=""      # optional, e.g. "infra/staging infra/shared". Empty = auto-detect.
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 2
ran=0; plan=$(mktemp); trap 'rm -f "$plan"' EXIT
fail()  { printf '%s\n' "$1" | tail -n 60 >&2; exit 2; }
check() { local name=$1 out; shift; ran=1
          out=$("$@" 2>&1 </dev/null) || fail "$name failed: $out"; }

# Skip when the repo is exactly as it was when the session started or last passed.
# "verify.sh start" (SessionStart hook) records the starting point.
state() { { git rev-parse HEAD; git ls-files -s; git diff --no-ext-diff
            git ls-files -o --exclude-standard
            git -c core.quotePath=false ls-files -o --exclude-standard | git hash-object --stdin-paths
          } 2>/dev/null | git hash-object --stdin; }
seen=""; now=""
if [ -z "${CI:-}" ] && [ ! -t 0 ]; then
  id=$(jq -r '.session_id // ""' 2>/dev/null)
  if [ -n "$id" ] && dir=$(git rev-parse --absolute-git-dir 2>/dev/null)/harness && mkdir -p "$dir"; then
    seen=$dir/$id; now=$(state)
    if [ "${1:-}" = start ]; then [ -f "$seen" ] || echo "$now" > "$seen"; fi
    if grep -qxF "$now" "$seen" 2>/dev/null; then exit 0; fi
  fi
fi
[ "${1:-}" != start ] || exit 0
export CI=1      # stops test runners from entering watch mode

if [ -z "$TF_ROOTS" ]; then
  TF_ROOTS=$(grep -rlE --include='*.tf' --exclude-dir=.terraform \
    '^[[:space:]]*(backend[[:space:]]+"|cloud[[:space:]]*\{)' . | sed 's|/[^/]*$||' | sort -u)
  [ -n "$TF_ROOTS" ] || ! compgen -G '*.tf' >/dev/null || TF_ROOTS=.
fi
if [ -n "$TF_ROOTS" ]; then
  TF=$(command -v terraform || command -v tofu) || fail "Terraform is not installed. Ask a human."
fi
for d in $TF_ROOTS; do
  check "terraform fmt ($d)"      "$TF" -chdir="$d" fmt -check -recursive
  check "terraform validate ($d)" "$TF" -chdir="$d" validate -no-color
  [ "${NO_PLAN:-}" != 1 ] || continue
  check "terraform plan ($d)"     "$TF" -chdir="$d" plan -no-color -input=false -lock=false -out="$plan"
  n=$("$TF" -chdir="$d" show -json "$plan" | jq '[.resource_changes[]?
      | select(.change.actions | index("delete"))] | length') || fail "cannot read the plan ($d)"
  [ "$n" -eq 0 ] || [[ "${ALLOW_DESTROY:-}" =~ ^(1|true)$ ]] ||
    fail "The plan in $d deletes or replaces $n resource(s). Change the code, or ask a human."
done
if [ -f package.json ]; then
  for s in lint typecheck test; do
    [ "$(jq -r --arg s "$s" '.scripts[$s] // ""' package.json)" = "" ] || check "npm run $s" npm run --silent "$s"
  done
fi
[ ! -f go.mod ] || check "go test" go test ./...
if [ -f pyproject.toml ] || [ -f pytest.ini ]; then
  [ -z "$(git ls-files -co --exclude-standard '*test_*.py' '*_test.py')" ] || check "pytest" python3 -m pytest -q
fi
[ "$ran" = 1 ] || { echo "verify.sh found nothing to check. Add your test command to it." >&2; exit 1; }
[ -z "$seen" ] || echo "$now" >> "$seen"
VERIFY

cat > $C.new <<'JSON'
{
  "permissions": {
    "deny": [
      "Read(~/.aws/**)",
      "Read(~/.kube/**)",
      "Edit(/.claude/hooks/**)",
      "Edit(/.claude/settings*.json)"
    ]
  },
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PROJECT_DIR}\"/.claude/hooks/verify.sh start"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "onFailure": "block",
            "command": "\"${CLAUDE_PROJECT_DIR}\"/.claude/hooks/guard.sh"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "timeout": 600,
            "command": "\"${CLAUDE_PROJECT_DIR}\"/.claude/hooks/verify.sh"
          }
        ]
      }
    ]
  }
}
JSON
[ -f $C ] || echo '{}' > $C
# Merge into existing settings: your own rules and hooks stay.
jq --slurpfile f $C.new '$f[0] as $n
  | def ours: (.command // "") | test("\\.claude/hooks/(guard|verify)\\.sh");
  .permissions.deny = ((.permissions.deny // []) + $n.permissions.deny | unique)
  | reduce ($n.hooks | keys[]) as $e (.; .hooks[$e] =
      ([(.hooks[$e] // [])[] | .hooks |= map(select(ours | not)) | select(.hooks | length > 0)]
       + $n.hooks[$e]))' $C > $C.tmp
mv $C.tmp $C; rm $C.new
chmod +x $H/guard.sh $H/verify.sh
# Keep a .bak only for files that really changed.
for f in $H/guard.sh $H/verify.sh $C; do
  [ ! -f $f.old ] || if cmp -s $f $f.old; then rm $f.old; else mv $f.old $f.bak; fi
done

bad=0
t() { local rc=0; jq -n --arg c "$2" '{tool_input:{command:$c}}' | $H/guard.sh 2>/dev/null || rc=$?
      if [ $rc = "$1" ]; then echo "  ok    $3  $2"; else echo "  FAIL  $3  $2"; bad=1; fi; }
echo "Testing the guard (nothing is executed):"
t 2 'terraform destroy'                 blocked
t 2 'bash -c "terraform destroy"'       blocked
t 2 'kubectl -n prod delete deploy api' blocked
t 2 'aws s3 rm s3://bucket --recursive' blocked
t 0 'terraform plan'                    allowed
t 0 'kubectl get pods'                  allowed
[ $bad = 0 ] || { echo "Guard test failed. Do not rely on it."; exit 1; }
echo "Installed. Commit .claude/, then restart Claude Code in this repo."
}
main
