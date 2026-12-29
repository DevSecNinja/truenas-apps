#!/usr/bin/env bats
# The host journal pipeline must redact sudo's JSON audit environments before
# shipping. TrueNAS 24.10-25.10 sudoers sets log_subcmds + log_format=json, so
# every command in a sudo session (TrueNAS cron included) is journalled with
# its full environment in "runenv"/"submitenv".
#
# Python's re matches these RE2-compatible patterns the same way as Alloy's Go
# regexp. Verified against Alloy v1.18.1 with the same fixtures on 2026-12-18.

setup_file() {
    command -v python3 >/dev/null || {
        printf 'Required tool missing: python3\n' >&2
        return 1
    }
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'

    CONFIG="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)/services/alloy/config/journal.alloy"
}

# Emulate the journal pipeline's stage.replace (every capture group of every
# match becomes `replace`) and its sudo_env_unredacted stage.drop. Journal
# lines arrive on stdin.
_pipeline() {
    python3 /dev/fd/3 "${CONFIG}" 3<<'PY'
import json
import re
import sys

config = open(sys.argv[1], encoding="utf-8").read()
block = re.search(r'(?ms)^loki\.process "journal" \{.*?^\}', config).group(0)
replace_stage = re.search(r'stage\.replace \{\s*expression = (".*")\s*replace\s*= (".*")', block)
drop_stage = re.search(
    r'stage\.drop \{\s*expression\s*= (".*")\s*drop_counter_reason = "sudo_env_unredacted"', block
)
expression, replacement = (json.loads(s) for s in replace_stage.groups())
drop_expression = json.loads(drop_stage.group(1))

for line in sys.stdin.read().splitlines():
    out, last = [], 0
    for match in re.finditer(expression, line):
        for group in range(1, (match.lastindex or 0) + 1):
            if match.start(group) >= 0:
                out.append(line[last:match.start(group)])
                out.append(replacement)
                last = match.end(group)
    line = "".join(out) + line[last:]
    print("DROPPED" if re.search(drop_expression, line) else line)
PY
}

@test "journal pipeline redacts sudo runenv and submitenv arrays" {
    run _pipeline <<'LINES'
sudo[1]: @cee:{"sudo":{"accept":{"submituser":"root","command":"/bin/find","runargv":["/bin/find","x"],"runenv":["SHELL=/usr/bin/zsh","SYNTH_TOKEN=leakvalue1","SYNTH_B=has]bracket","SYNTH_C=has\"quote\\back"],"submitenv":["SYNTH_D=leakvalue2"],"runcwd":"/mnt"}}}
@cee:{"sudo":{"accept":{"command":"/bin/true","runenv": [ "SYNTH_E=leakvalue3" , "X=1" ] ,"runuid":950}}}
LINES
    assert_success
    refute_output --partial "leakvalue"
    refute_output --partial "bracket"
    refute_output --partial "DROPPED"
    assert_line --index 0 'sudo[1]: @cee:{"sudo":{"accept":{"submituser":"root","command":"/bin/find","runargv":["/bin/find","x"],"runenv":"<redacted>","submitenv":"<redacted>","runcwd":"/mnt"}}}'
    assert_line --index 1 --partial '"runenv": "<redacted>" ,"runuid":950'
}

@test "journal pipeline drops a sudo record whose env array cannot be redacted" {
    run _pipeline <<'LINES'
@cee:{"sudo":{"accept":{"command":"/bin/find","runenv":["SYNTH_F=leakvalue4","SYNTH_G=trunc
@cee:{"sudo":{"accept":{"command":"/bin/find","runenv":["X=1"],"submitenv":["<SYNTH_TOKEN=leakvalue5
@cee:{"sudo":{"accept":{"command":"/bin/find","runenv":["<redacted>","SYNTH_H=leakvalue6
@cee:{"sudo":{"accept":{"command":"/bin/true","runenv":[1,"SYNTH_I=leakvalue7"],"runuid":0}}}
plain journal line kept
LINES
    assert_success
    assert_line --index 0 "DROPPED"
    assert_line --index 1 "DROPPED"
    assert_line --index 2 "DROPPED"
    assert_line --index 3 "DROPPED"
    assert_line --index 4 "plain journal line kept"
}

@test "sudo env redaction runs before any journal stage that could forward the line" {
    local journal_start first_stage
    journal_start=$(grep -n '^loki\.process "journal" {' "${CONFIG}" | cut -d: -f1)
    first_stage=$(awk -v s="${journal_start}" 'NR > s && /^[[:space:]]*stage\./ { print; exit }' "${CONFIG}")
    [[ "${first_stage}" == *"stage.replace {"* ]] || fail "first journal stage is not the env redaction: ${first_stage}"
}
