#!/usr/bin/env bash
# Tests the kit end to end in temporary repos. Nothing touches a real cloud.
#   bash tests/test.sh
set -uo pipefail
kit=$(cd "$(dirname "$0")/.." && pwd); tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
unset CI ALLOW_DESTROY NO_PLAN CLAUDE_PROJECT_DIR
pass=0; bad=0
is() { if [ "$2" = "$3" ]; then pass=$((pass+1)); else bad=$((bad+1)); echo "FAIL: $1 (want $2, got $3)"; fi; }
repo() { # repo NAME: new git repo with the kit installed and a remote
  git init -q --bare "$tmp/$1.git"; git init -q "$tmp/$1"; cd "$tmp/$1" || exit 1
  git config user.email test@example.com; git config user.name test
  bash "$kit/install.sh" >/dev/null || { echo "FAIL: install.sh"; exit 1; }
  git remote add origin "$tmp/$1.git"; }
save() { git add -A; git commit -qm "${1:-save}"; git push -qu origin HEAD 2>/dev/null; }
hook() { echo '{"session_id":"s1"}' | .claude/hooks/verify.sh "$@" >"$tmp/out" 2>&1; echo $?; }
guard() { jq -n --arg c "$1" '{tool_input:{command:$c}}' | "$g" >/dev/null 2>&1; echo $?; }

echo "== guard ($(uname -s), bash $BASH_VERSION, hooks use $(env bash -c 'echo $BASH_VERSION'))"
repo guard; g=$PWD/.claude/hooks/guard.sh
while IFS= read -r c; do is "must block: $c" 2 "$(guard "$c")"; done <<'LIST'
terraform destroy
cd infra && terraform destroy -auto-approve
bash -c "terraform destroy"
/usr/local/bin/terraform destroy
terraform -chdir=prod apply -auto-approve
terraform apply plan.out
terraform state rm aws_db_instance.main
AWS_PROFILE=prod terraform destroy
(terraform destroy)
tofu destroy
terragrunt run-all apply
pulumi destroy --yes
cdk destroy --all
kubectl delete ns prod
kubectl -n prod delete deploy api
ssh bastion 'kubectl delete ns prod'
kubectl drain node-1
helm -n prod uninstall api
aws rds delete-db-instance --db-instance-identifier x
aws ec2 terminate-instances --instance-ids i-1
aws --profile prod s3 rm s3://bucket --recursive
aws s3 sync a s3://b --delete
aws kms schedule-key-deletion --key-id x
az group delete -n rg
gcloud compute instances delete x
git push --force
git push -f origin main
git push origin +main
LIST
is "must block: multi-line" 2 "$(guard "$(printf 'terraform \\\n  destroy')")"
while IFS= read -r c; do is "must allow: $c" 0 "$(guard "$c")"; done <<'LIST'
terraform init
terraform plan -out=p
terraform fmt -recursive
terraform state list
kubectl get pods -n prod
kubectl logs delete-worker-1
kubectl get pods | grep delete
kubectl apply -f x.yaml
helm upgrade api ./chart
aws s3 ls
aws ec2 describe-instances
aws s3 sync a s3://b
git push -u origin fix/apply-retry
gh pr create --fill
npm run delete-cache
rm -rf node_modules
LIST
is "bad input blocks" 2 "$(echo 'oops{' | "$g" >/dev/null 2>&1; echo $?)"
sed 's/apply|//' "$g" > "$tmp/g2"; chmod +x "$tmp/g2"; g=$tmp/g2
is "staging edit: apply allowed" 0 "$(guard 'terraform apply')"
is "staging edit: destroy still blocked" 2 "$(guard 'terraform apply -destroy')"

echo "== installer"
git init -q "$tmp/merge"; cd "$tmp/merge" || exit 1; mkdir .claude
echo '{"model":"x","permissions":{"deny":["Read(.env)"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}' > .claude/settings.json
bash "$kit/install.sh" >/dev/null; cp .claude/settings.json "$tmp/first"; bash "$kit/install.sh" >/dev/null
is "second run changes nothing" 0 "$(cmp -s .claude/settings.json "$tmp/first"; echo $?)"
is "existing settings kept" '["x",true,"echo mine",2]' "$(jq -c '[.model,(.permissions.deny|index("Read(.env)")!=null),.hooks.Stop[0].hooks[0].command,(.hooks.Stop|length)]' .claude/settings.json)"

git init -q "$tmp/pipe"; cd "$tmp/pipe" || exit 1
is "works as curl | bash" 0 "$(cat "$kit/install.sh" | bash >/dev/null 2>&1; echo $?)"
is "piped install is identical" 0 "$(diff -r .claude/hooks "$tmp/guard/.claude/hooks" >/dev/null; echo $?)"
git init -q "$tmp/cut"; cd "$tmp/cut" || exit 1
head -c 3000 "$kit/install.sh" | bash >/dev/null 2>&1
is "cut-off download installs nothing" no "$([ -e .claude ] && echo yes || echo no)"

echo "== verify"
repo flow; echo '{"scripts":{"test":"bash t.sh"}}' > package.json; echo 'exit 0' > t.sh; save
is "session start" 0 "$(hook start)"
is "nothing changed: skipped" 0 "$(hook)"
git checkout -qb feature; echo 'exit 1' > t.sh; save broken
is "broken work, committed and pushed: caught" 2 "$(hook)"
is "session start again (resume) does not hide it" 2 "$(hook start >/dev/null; hook)"
echo 'exit 0' > t.sh; is "fixed: passes" 0 "$(hook)"
save; echo '{"scripts":{"test":"exit 1"}}' > package.json; save
is "CI fails on red tests" 2 "$(CI=true .claude/hooks/verify.sh >/dev/null 2>&1 </dev/null; echo $?)"
repo wip; echo '{"scripts":{"test":"exit 1"}}' > package.json; save; echo wip > notes.txt
is "your own unfinished work: question is not blocked" 0 "$(hook start >/dev/null; hook)"
echo more >> notes.txt; is "agent changed an untracked file: checked" 2 "$(hook)"
repo empty; echo x > README; is "no checks found: says so" 1 "$(hook)"

if TF=$(command -v terraform || command -v tofu); then
  echo "== verify with $("$TF" version | head -1)"
  repo tf; mkdir -p infra/prod; printf '.terraform*\n*.tfstate*\n' > .gitignore
  db() { printf 'terraform {\n  backend "local" {}\n}\n%b' "$1" > infra/prod/main.tf; }
  db 'resource "terraform_data" "db" {\n  input = "a"\n}\n'; save
  (cd infra/prod && "$TF" init >/dev/null && "$TF" apply -auto-approve >/dev/null) || echo "FAIL: setup"
  is "unchanged infra passes in CI" 0 "$(CI=true .claude/hooks/verify.sh >/dev/null 2>&1 </dev/null; echo $?)"
  hook start >/dev/null
  db 'resource "terraform_data" "db" {\n  input = "b"\n}\n'; is "in-place change passes" 0 "$(hook)"
  db ''; is "plan that deletes: caught" 2 "$(hook)"; is "message" 1 "$(grep -c 'deletes or replaces 1' "$tmp/out")"
  is "ALLOW_DESTROY=false (CI, no label): caught" 2 "$(ALLOW_DESTROY=false hook)"
  is "ALLOW_DESTROY=true (CI, label): passes" 0 "$(CI=true ALLOW_DESTROY=true .claude/hooks/verify.sh >/dev/null 2>&1 </dev/null; echo $?)"
  is "ALLOW_DESTROY=1" 0 "$(ALLOW_DESTROY=1 hook)"
  db '\nvariable "v" {}\n'; is "plan that fails: caught" 2 "$(hook)"
  is "NO_PLAN=1 still validates" 0 "$(NO_PLAN=1 hook)"
  db 'output "x" {\n  value = var.nope\n}\n'; is "invalid code: caught without a plan" 2 "$(NO_PLAN=1 hook)"
else echo "== Terraform not installed: skipping its tests"; fi

echo "$pass passed, $bad failed"; [ "$bad" = 0 ]
