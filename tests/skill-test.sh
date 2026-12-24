#!/bin/zsh
# tests/skill-test.sh LIBERTTY_BINARY. Every agent folder, including those
# chosen via environment variables, belongs to this test.
set -eu
L=$1
T=$(mktemp -d /tmp/libertty-skill.XXXXXXXX)
trap 'rm -r -- "$T"' EXIT
export XDG_CONFIG_HOME="$T/config" LIBERTTY_DATA_DIR="$T/data" LIBERTTY_DAEMON_SOCKET="$T/d.sock" \
    CLAUDE_CONFIG_DIR="$T/env claude" CODEX_HOME="$T/env codex"
unset LIBERTTY_SESSION
claude="$T/explicit claude"
codex="$T/explicit codex"
both=(--claude-dir "$claude" --codex-dir "$codex")
mkdir -p "$XDG_CONFIG_HOME/libertty" "$LIBERTTY_DATA_DIR" "$CLAUDE_CONFIG_DIR" "$CODEX_HOME" "$claude" "$codex"
echo '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"model":"opus"}' > "$claude/settings.json"
printf 'model = "test"\n\n[tui]\nnotifications = true\n' > "$codex/config.toml"
cp "$codex/config.toml" "$T/original.toml"
skill=skills/libertty/SKILL.md

expect_status() {
    local expected=$1 result=0
    shift
    "$L" +skill "$@" < /dev/null > "$T/output" 2>&1 || result=$?
    [[ $result == $expected ]] || { echo "FAIL  $* returned $result instead of $expected"; exit 1; }
}
check_rows() {
    local expected=$1
    shift
    "$L" +skill status --json "$@" > "$T/status.json"
    python3 -I - "$T/status.json" "$expected" <<'PY'
import json, sys
with open(sys.argv[1]) as src:
    rows = json.load(src)
actual = []
for row in rows:
    guide = "current" if row["current"] else "changed" if row["installed"] else "missing"
    assert row["path"].endswith("/skills/libertty/SKILL.md")
    actual.append("/".join([row["agent"], guide, row["hooks"]]))
assert " ".join(actual) == sys.argv[2], rows
PY
}

check_rows 'claude/missing/missing codex/missing/missing' "$both[@]"
expect_status 2 status --agent unknown
expect_status 2 show --yes
expect_status 1 setup "$both[@]"
expect_status 0 setup "$both[@]" --dry-run
[[ ! -e "$claude/$skill" && ! -e "$codex/$skill" ]]
"$L" +skill show > "$T/guide"
grep -q 'name: libertty' "$T/guide"
expect_status 0 setup "$both[@]" --yes
cmp "$T/guide" "$claude/$skill"
cmp "$T/guide" "$codex/$skill"
check_rows 'claude/current/current codex/current/current' "$both[@]"
check_rows 'codex/current/current' --codex-dir "$codex"
check_rows 'claude/current/current' --agent claude "$both[@]"
check_rows 'claude/missing/missing codex/missing/missing'
expect_status 0 setup "$both[@]"
grep -q 'nothing to do' "$T/output"
echo 'ok    show, status, confirmation, dry run and repeated setup'

echo 'local note' >> "$claude/$skill"
python3 -I - "$claude/settings.json" <<'PY'
import json, sys
with open(sys.argv[1]) as src:
    settings = json.load(src)
del settings["hooks"]["SessionStart"]
with open(sys.argv[1], "w") as dst:
    json.dump(settings, dst)
PY
check_rows 'claude/changed/changed codex/current/current' "$both[@]"
expect_status 0 remove "$both[@]" --dry-run
cmp "$T/guide" "$codex/$skill"
expect_status 0 remove "$both[@]" --yes
check_rows 'claude/missing/missing codex/missing/missing' "$both[@]"
[[ ! -e "$claude/$skill" && ! -e "$codex/$skill" ]]
grep -q 'local note' "$claude/$skill".libertty-backup-*
grep -q 'say done' "$claude/settings.json"
cmp "$T/original.toml" "$codex/config.toml"
expect_status 0 remove "$both[@]"
echo 'ok    modified skill, partial hooks, backup and idempotent removal'

expect_status 0 setup --agent claude --yes
check_rows 'claude/current/current' --agent claude
expect_status 0 remove --agent claude --yes
echo '{' > "$CLAUDE_CONFIG_DIR/settings.json"
echo 'notify = ["say", "done"]' > "$CODEX_HOME/config.toml"
check_rows 'claude/missing/unreadable codex/missing/conflict'
expect_status 1 setup --agent codex --yes
grep -q 'say' "$CODEX_HOME/config.toml"
[[ ! -e "$CODEX_HOME/$skill" ]]
echo 'ok    environment overrides and user-owned Codex notify'
echo 'skill: all passed'
