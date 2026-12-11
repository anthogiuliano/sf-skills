#!/usr/bin/env bash
# prod-check must judge the org sf will actually deploy to. A stub `sf` answers
# `org list` and `config get`, so nothing reaches an org. The default org is a sandbox.
set -euo pipefail

GATE="$(cd "$(dirname "$0")/.." && pwd)/sf-deploy-gate"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/sf" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "org list") cat <<'JSON'
{"result":{"nonScratchOrgs":[
  {"alias":"my-prod","username":"a@example.com","instanceUrl":"https://example.my.salesforce.com","isSandbox":false},
  {"alias":"my-sandbox","username":"a@example.com.sbx","instanceUrl":"https://example--sbx.sandbox.my.salesforce.com","isSandbox":true}],
 "scratchOrgs":[]}}
JSON
  ;;
  "config get") echo '{"result":[{"name":"target-org","value":"my-sandbox"}]}' ;;
esac
SH
chmod +x "$TMP/sf"
export PATH="$TMP:$PATH"

pass=0 fail=0
check() {
  local want="$1" cmd="$2" out got
  out=$(jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' | "$GATE" prod-check 2>/dev/null || true)
  if grep -q '"deny"' <<<"$out"; then got=deny; else got=allow; fi
  if [ "$got" = "$want" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL want=$want got=$got :: $cmd"; fi
}

# Baseline: the explicit or default target decides.
check allow 'sf project deploy start -o my-sandbox -d force-app'
check allow 'sf project deploy start -d force-app'
check deny  'sf project deploy start -o my-prod -d force-app'

# A second deploy hidden in eval/sh -c is not described by the visible call's target.
check deny  'sf project deploy start -o my-sandbox -d force-app && bash -c "sf project deploy start -o my-prod -d force-app"'
check deny  'sf project deploy start -o my-sandbox -d force-app && eval "sf project deploy start -o my-prod -d force-app"'
# sf_shim marks a shell reading a heredoc as opaque too, so a heredoc-fed deploy denies.
check deny  "bash <<'EOF'
sf project deploy start -o my-sandbox -d force-app
EOF"

# With no -o, a changed org context means the default read by the hook is not sf's target.
check deny  'SF_TARGET_ORG=my-prod sf project deploy start -d force-app'
check deny  'export SF_TARGET_ORG=my-prod; sf project deploy start -d force-app'
check deny  'cd ../other-project && sf project deploy start -d force-app'
# An explicit -o wins over the environment and cwd, so these stay allowed.
check allow 'SF_TARGET_ORG=my-prod sf project deploy start -o my-sandbox -d force-app'
check allow 'cd ../other-project && sf project deploy start -o my-sandbox -d force-app'

echo "sf-deploy-gate target: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
