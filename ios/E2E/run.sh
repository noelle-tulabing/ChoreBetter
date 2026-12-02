#!/bin/sh
# Runs the end-to-end requirement tests against the live Supabase project. No other steps:
# test00 wipes the e2e accounts' data first. One-time setup: supabase/e2e_setup.sql + .e2e_password.
cd "$(dirname "$0")" || exit 1
if [ -z "$E2E_PASSWORD" ]; then
  [ -f .e2e_password ] || { echo "Missing ios/E2E/.e2e_password (see supabase/e2e_setup.sql)."; exit 1; }
  E2E_PASSWORD=$(cat .e2e_password); export E2E_PASSWORD
fi
log=$(mktemp)
swift test >"$log" 2>&1
status=$?
sed 's/\x1b\[[0-9;]*m//g' "$log" \
  | grep -E "^Test Case .*(passed|failed)|\.swift:[0-9]+: error: |^error: |Executed [0-9]+ tests?, with" \
  | sed "s/-\[E2ETests.RequirementsE2ETests //; s/\]//" | awk '!seen[$0]++'
[ $status -eq 0 ] || echo "FAILED (full log: $log)"
exit $status
