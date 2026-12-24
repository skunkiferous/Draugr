#!/usr/bin/env bats
# Test the rules that give a mound access to Windows and WSL services.
# Draugr reads the current address, replaces rules it wrote for older
# addresses, and preserves rules from other sources.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    SANDBOX="draugr-$(basename "$REPO")"
    export DR_MOCK_NAME="$SANDBOX" DR_MOCK_STATE=running
    dr_fake_sbx_root
}

teardown() { dr_test_teardown; }

# The helpers run in-process, so nothing ran the configuration cascade for them.
# The dr-* commands get this from their own dr_context.
load_helpers() {
    dr_load_common
    DRAUGR_SANDBOX=$SANDBOX
}

# --- the address ------------------------------------------------------------

@test "dr_host_ip: reports the address this host would leave from" {
    load_helpers
    run dr_host_ip
    [ "$status" -eq 0 ]
    [ "$output" = "172.19.192.26" ]
}

@test "dr_host_ip: returns failure when the route has no source address" {
    # An empty string that looks like a success becomes ":8080", and goes to sbx
    # as a rule. That rule then matches nothing.
    export DR_MOCK_HOST_IP=
    load_helpers
    run dr_host_ip
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

# --- which rules are ours ---------------------------------------------------

@test "dr_reach_rules: finds the rule written for that port" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    load_helpers
    run dr_reach_rules wsl 11434
    [ "$output" = "rule-0" ]
}

@test "dr_reach_rules: a rule for another port is not ours to remove" {
    export DR_MOCK_ADHOC="172.19.192.26:5432"
    load_helpers
    run dr_reach_rules wsl 11434
    [ -z "$output" ]
}

@test "dr_reach_rules: ignores rules supplied by a kit" {
    # editable:false tells them apart, the same as in dr_policy_adhoc. A removal
    # of a kit rule here silently undoes what the kit composed.
    export DR_MOCK_KITHOST="172.19.192.26:11434"
    load_helpers
    run dr_reach_rules wsl 11434
    [ -z "$output" ]
}

@test "dr_reach_rules: a rule holding several resources is left alone" {
    # This command always writes one resource for each rule. Thus a rule with
    # more than one came from another source. Its removal also removes the
    # other resources.
    export DR_MOCK_MULTI="172.19.192.26:11434 example.com:443"
    load_helpers
    run dr_reach_rules wsl 11434
    [ -z "$output" ]
}

@test "dr_reach_rules: a hostname on that port is not an address rule" {
    export DR_MOCK_ADHOC="ollama.example.com:11434"
    load_helpers
    run dr_reach_rules wsl 11434
    [ -z "$output" ]
}

# --- opening ----------------------------------------------------------------

@test "dr-reach: opens the port at the address the host has now" {
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"172.19.192.26:11434"* ]]
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:11434" "$DR_MOCK_LOG"
}

@test "dr-reach: keeps the existing rule for the current address" {
    # This runs at each dr-up. A new rule each time changes the machine state
    # without need, and makes the output useless.
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"already open"* ]]
    ! grep -q "policy allow" "$DR_MOCK_LOG" || return 1
    ! grep -q "policy rm" "$DR_MOCK_LOG"
}

@test "dr-reach: an address from a previous boot is replaced" {
    export DR_MOCK_ADHOC="10.0.0.5:11434"
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"replaced 1 old"* ]]
    grep -q "policy rm network --sandbox $SANDBOX --id rule-0" "$DR_MOCK_LOG"
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:11434" "$DR_MOCK_LOG"
}

@test "dr-reach: removes the old rule before it adds the new one" {
    # After a reboot, the machine can get back an old address. A removal after
    # the add then deletes the new rule. The port stays closed, but the command
    # reports a success.
    export DR_MOCK_ADHOC="172.19.192.26:11434 10.0.0.5:11434"
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    rm_line=$(grep -n "policy rm" "$DR_MOCK_LOG" | tail -1 | cut -d: -f1)
    allow_line=$(grep -n "policy allow" "$DR_MOCK_LOG" | tail -1 | cut -d: -f1)
    [ "$rm_line" -lt "$allow_line" ]
}

@test "dr-reach: a rule for a different port survives the refresh" {
    export DR_MOCK_ADHOC="10.0.0.5:5432"
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    ! grep -q "policy rm" "$DR_MOCK_LOG"
}

# --- closing ----------------------------------------------------------------

@test "dr-reach --close: removes the rule for that port" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    run dr-reach wsl --close 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"closed wsl 11434"* ]]
    grep -q "policy rm network --sandbox $SANDBOX --id rule-0" "$DR_MOCK_LOG"
}

@test "dr-reach --close: returns success if the port is already closed" {
    run dr-reach wsl --close 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"was not open"* ]]
}

# "closed" IS A SECURITY CLAIM. Before, the counter was raised beside the
# warning whatever sbx answered, so a removal that failed still produced
# "closed host port 11434 ... (1 rule(s))" and exit 0, and the caller believed
# the agent can no longer reach a host service that is still allowed.
#
# DR_MOCK_FAIL_AT, not DR_MOCK_FAIL: the listing must succeed, or the removal is
# never reached and the test passes for the wrong reason.
@test "dr-reach --close: a removal that fails is not reported as closed" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy rm"
    run dr-reach wsl --close 11434
    [ "$status" -ne 0 ]
    [[ "$output" == *"NOT closed"* ]]
    [[ "$output" != *"closed host port 11434 for"* ]]
}

@test "dr-reach --close: a rule listing that fails removes nothing" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy ls"
    run dr-reach wsl --close 11434
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot list the policy rules"* ]]
    [[ "$output" != *"was not open"* ]]
    run grep -c "policy rm" "$DR_MOCK_LOG"
    [ "$status" -ne 0 ]
}

# The refresh path made the same claim: it counted a stale rule as replaced
# before asking sbx to remove it, so "replaced 1 old rule(s)" appeared
# while the old address was still allowed next to the new one.
@test "dr-reach: stops the refresh if removal of the old rule fails" {
    export DR_MOCK_ADHOC="10.0.0.5:11434"
    export DR_MOCK_FAIL_AT="policy rm"
    run dr-reach wsl 11434
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not remove the old rule"* ]]
    [[ "$output" != *"replaced"* ]]
    # And no second rule was added beside the one that stayed.
    run grep -c "policy allow" "$DR_MOCK_LOG"
    [ "$status" -ne 0 ]
}

# --- refusals ---------------------------------------------------------------

@test "dr-reach: refuses something that is not a port number" {
    # sbx takes "11434/tcp" as a hostname, matches nothing, and looks exactly
    # like a rule that was never added.
    run dr-reach wsl 11434/tcp
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a port number"* ]]
    ! grep -q "policy allow" "$DR_MOCK_LOG"
}

@test "dr-reach: refuses a port outside the range" {
    run dr-reach wsl 70000
    [ "$status" -ne 0 ]
    [[ "$output" == *"out of range"* ]]
}

@test "dr-reach: reports when WSL has no address for the rule" {
    export DR_MOCK_HOST_IP=
    run dr-reach wsl 11434
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not find the address of the WSL machine"* ]]
    ! grep -q "policy allow" "$DR_MOCK_LOG"
}

# --- the loopback trap ------------------------------------------------------

@test "dr-reach: warns when the service is bound to loopback only" {
    # The rule is still added, because a correct restart of the service can
    # come soon. But in the mound, 127.0.0.1 is the mound. Thus this fails in
    # the same way as a policy denial.
    export DR_MOCK_LISTEN="127.0.0.1:11434"
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"listens only on loopback"* ]]
    grep -q "policy allow network" "$DR_MOCK_LOG"
}

@test "dr-reach: no warning when it is bound to every interface" {
    export DR_MOCK_LISTEN="*:11434"
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    [[ "$output" != *"loopback only"* ]]
}

@test "dr-reach: prints no loopback warning if no service listens" {
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    [[ "$output" != *"loopback only"* ]]
}

# --- a query that failed is not an empty answer ------------------------------
#
# Each helper here reads the policy and reports what it found. An empty answer
# is a claim about the policy: no rule of ours, no open port, nothing to
# remove. A query that failed read no policy at all, so it must not arrive as
# one. dr_policy_adhoc has separated the two since dr-rm needed it.

@test "dr_reach_rules: a failed query returns 2, not an empty list" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy ls"
    load_helpers
    run dr_reach_rules wsl 11434
    [ "$status" -eq 2 ]
}

@test "dr_reach_open: a failed query returns 2, not a closed port" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy ls"
    load_helpers
    run dr_reach_open wsl 11434
    [ "$status" -eq 2 ]
}

# The listing prints "no wsl port rules" when it found none. That sentence
# must never come from a query that read nothing.
@test "dr-reach: a failed query stops the listing instead of claiming nothing" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy ls"
    run dr-reach wsl
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot list"* ]]
    [[ "$output" != *"no wsl port"* ]]
}

# Nothing may be removed on the strength of a list that was never read. The
# old code removed nothing and reported the port closed.
@test "dr-reach --close: a failed query removes nothing and does not claim success" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy ls"
    run dr-reach wsl --close 11434
    [ "$status" -ne 0 ]
    ! grep -q "policy rm" "$DR_MOCK_LOG"
}

# Opening must not add a rule next to rules it could not read. Name the stop
# that fired: the check for "is it open already" comes first, and a later
# check would also stop this, so only the message tells them apart.
@test "dr-reach: a failed query opens nothing, and stops at the first check" {
    export DR_MOCK_FAIL_AT="policy ls"
    run dr-reach wsl 11434
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot read the policy rules"* ]]
    ! grep -q "policy allow" "$DR_MOCK_LOG"
}

# These three callers query the policy a second time, after an earlier query
# succeeded, so DR_MOCK_FAIL_AFTER is what reaches them. The ordinals were
# measured: a listing queries once per side and then once more to print it;
# an --only run queries for the port, for the unrequested ports, and for the
# file it writes into the mound.

# The report loop ran in a process substitution, where a failure is invisible.
# It would print a heading and then nothing under it.
@test "dr-reach: a query that fails while printing the listing says the list is short" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy ls" DR_MOCK_FAIL_AFTER=1
    run dr-reach wsl
    [ "$status" -ne 0 ]
    [[ "$output" == *"incomplete"* ]]
}

# The file carries the open ports into the mound. An empty list there says
# every port is closed, so a failed query must leave the old file alone. The
# port itself was opened, so this warns and the command still succeeds.
@test "dr-reach: a failed query leaves the address file in the mound alone" {
    export DR_MOCK_FAIL_AT="policy ls" DR_MOCK_FAIL_AFTER=2
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"address file in the mound was left as it was"* ]]
    grep -q "policy allow" "$DR_MOCK_LOG"
}

# A courtesy report at the end of work that succeeded. Silence here would read
# as "no unrequested port is open", which nothing checked.
@test "dr-reach --only: a failed query does not claim there are no extra ports" {
    export DR_MOCK_FAIL_AT="policy ls" DR_MOCK_FAIL_AFTER=2
    run dr-reach wsl --only 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"could not check"* ]]
    [[ "$output" == *"does not ask for"* ]]
}

# --- listing ----------------------------------------------------------------

@test "dr-reach: reports no rules and names the configuration key" {
    run dr-reach wsl
    [ "$status" -eq 0 ]
    [[ "$output" == *"no wsl port"* ]]
    [[ "$output" == *"DRAUGR_WSL_REACH"* ]]
}

@test "dr-reach: a rule for a former address is listed as stale" {
    # A reboot leaves this state. Without this, it looks the same as a working
    # rule.
    export DR_MOCK_ADHOC="10.0.0.5:11434"
    run dr-reach wsl
    [ "$status" -eq 0 ]
    [[ "$output" == *"10.0.0.5:11434"* ]]
    [[ "$output" == *"old. The WSL machine is now"* ]]
}

@test "dr-reach: a current rule is not called stale" {
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    run dr-reach wsl
    [ "$status" -eq 0 ]
    [[ "$output" == *"172.19.192.26:11434"* ]]
    [[ "$output" != *"stale"* ]]
}

@test "dr-reach: listing changes nothing" {
    export DR_MOCK_ADHOC="10.0.0.5:11434"
    run dr-reach wsl
    ! grep -q "policy allow" "$DR_MOCK_LOG" || return 1
    ! grep -q "policy rm" "$DR_MOCK_LOG"
}

# --- dr-up applies it -------------------------------------------------------

@test "dr-up: DRAUGR_WSL_REACH is applied on every start" {
    # Not only on the create. The address is true only for this boot. Thus the
    # important up is the first one after a reboot, when the mound already
    # exists, and nothing is created.
    export DRAUGR_WSL_REACH=11434
    run dr-up
    [ "$status" -eq 0 ]
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:11434" "$DR_MOCK_LOG"
}

@test "dr-up: several host ports are all applied" {
    export DRAUGR_WSL_REACH="11434 5432"
    run dr-up
    [ "$status" -eq 0 ]
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:11434" "$DR_MOCK_LOG"
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:5432" "$DR_MOCK_LOG"
}

@test "dr-up: with none declared, no policy call is made at all" {
    run dr-up
    [ "$status" -eq 0 ]
    ! grep -q "policy allow" "$DR_MOCK_LOG"
}

# --- tell the mound where this host is ---------------------------------------
#
# The mound sees its own addresses. dr-reach writes the WSL address
# into the mound. The tests read the command arguments because this mock
# does not create a filesystem for the mound.

@test "dr-reach: writes the WSL address into the mound" {
    run dr-reach wsl 11435
    [ "$status" -eq 0 ]
    grep -q "DRAUGR_HOST_ADDR=172.19.192.26" "$DR_MOCK_LOG"
    grep -q "HOME/.draugr/host.env" "$DR_MOCK_LOG"
}

@test "dr-reach: writes the port rules currently in force" {
    # A second port that this run did not touch still belongs in the file. The
    # numbers are sorted, so that the content does not change between runs.
    export DR_MOCK_ADHOC="172.19.192.26:11435 172.19.192.26:5432"
    run dr-reach wsl 11435
    [ "$status" -eq 0 ]
    grep -q 'DRAUGR_WSL_REACH="5432 11435"' "$DR_MOCK_LOG"
}

@test "dr-reach: an address from a previous boot is not written in" {
    # Only the rules for the CURRENT address count. Thus an old rule from a
    # reboot cannot add a port that the mound then cannot reach.
    export DR_MOCK_ADHOC="10.0.0.5:9999"
    run dr-reach wsl 11435
    [ "$status" -eq 0 ]
    ! grep -q "9999" "$DR_MOCK_LOG"
}

@test "dr-reach: writes nothing into a mound that is not running" {
    # A start of one only to put a file in it makes a --close into a boot.
    export DR_MOCK_STATE=stopped
    run dr-reach wsl 11435
    [ "$status" -eq 0 ]
    ! grep -q "DRAUGR_HOST_ADDR" "$DR_MOCK_LOG"
}

@test "dr-up: the host address reaches the mound" {
    export DRAUGR_WSL_REACH=11435
    run dr-up
    [ "$status" -eq 0 ]
    grep -q "DRAUGR_HOST_ADDR=172.19.192.26" "$DR_MOCK_LOG"
}

# --- what a 0.0.0.0 bind inside WSL reaches ---------------------------------
#
# The two reporters behind the dr-doctor lines. Each answers a question about
# the network of somebody, so the test that matters most is the one proving that a
# "could not find out" never arrives as "not on your LAN".
#
# The seam is _dr_wslconfig: these tests source common.sh and then replace it,
# which is why there is no cmd.exe mock. The value set, the default and the
# "unknown values use NAT" rule are from the wsl-config documentation of
# Microsoft. dr_wsl_net_mode holds the mapping and the reasons.

# wslconfig <text>: make that text the .wslconfig of this machine. Call it
# after load_helpers, which defines the function this one replaces.
wslconfig() {
    printf '%s' "$1" > "$DR_TMP/wslconfig"
    eval '_dr_wslconfig() { printf "%s" "'"$DR_TMP"'/wslconfig"; }'
}

@test "dr_wsl_net_mode: no .wslconfig is the documented default, and it is confined" {
    load_helpers
    eval '_dr_wslconfig() { printf "%s" "'"$DR_TMP"'/absent"; }'
    run dr_wsl_net_mode
    [ "$status" -eq 0 ]
    [ "$output" = "default" ]
}

@test "dr_wsl_net_mode: mirrored is 1, and the mode is named" {
    load_helpers
    wslconfig '[wsl2]
networkingMode=mirrored
'
    run dr_wsl_net_mode
    [ "$status" -eq 1 ]
    [ "$output" = "mirrored" ]
}

@test "dr_wsl_net_mode: bridged is 1 too, because that bind is on the LAN as well" {
    load_helpers
    wslconfig '[wsl2]
networkingMode=bridged
'
    run dr_wsl_net_mode
    [ "$status" -eq 1 ]
    [ "$output" = "bridged" ]
}

@test "dr_wsl_net_mode: nat is read whatever the case and the spacing" {
    # The documentation spells one of its own keys two ways and uses both
    # key=value and key = value, so neither can be assumed.
    load_helpers
    wslconfig '[WSL2]
  NetworkingMode   =   NAT
'
    run dr_wsl_net_mode
    [ "$status" -eq 0 ]
    [ "$output" = "nat" ]
}

@test "dr_wsl_net_mode: returns 2 for consomme" {
    # WSL falls back to consomme from a failed NAT, so it is probably confined.
    # "Probably" is not a thing to print about the LAN of somebody.
    load_helpers
    wslconfig '[wsl2]
networkingMode=consomme
'
    run dr_wsl_net_mode
    [ "$status" -eq 2 ]
    [ "$output" = "consomme" ]
}

@test "dr_wsl_net_mode: a value WSL does not know is NAT, as its documentation says" {
    # "If the value is nat or an unknown value, NAT network mode is used." The
    # answer is 0, and the printed mode is still what was read, not "nat".
    load_helpers
    wslconfig '[wsl2]
networkingMode=banana
'
    run dr_wsl_net_mode
    [ "$status" -eq 0 ]
    [ "$output" = "banana" ]
}

@test "dr_wsl_net_mode: networkingMode outside [wsl2] is 2, never a silent 0" {
    # The key shipped under [experimental] in WSL 2.0.0 and errors in the wild
    # still name experimental.networkingMode. Ignoring it is the one path that
    # can print a false "not on your LAN".
    load_helpers
    wslconfig '[experimental]
networkingMode=mirrored
'
    run dr_wsl_net_mode
    [ "$status" -eq 2 ]
    [ "$output" = "mirrored" ]
}

@test "dr_wsl_net_mode: a [wsl2] value settles it, whatever another section says" {
    load_helpers
    wslconfig '[experimental]
networkingMode=mirrored
[wsl2]
networkingMode=nat
'
    run dr_wsl_net_mode
    [ "$status" -eq 0 ]
    [ "$output" = "nat" ]
}

@test "dr_wsl_net_mode: CRLF and a UTF-8 BOM do not hide the section" {
    # The file is edited on Windows. Notepad writes both.
    load_helpers
    printf '\xef\xbb\xbf[wsl2]\r\nnetworkingMode=mirrored\r\n' > "$DR_TMP/wslconfig"
    eval '_dr_wslconfig() { printf "%s" "'"$DR_TMP"'/wslconfig"; }'
    run dr_wsl_net_mode
    [ "$status" -eq 1 ]
    [ "$output" = "mirrored" ]
}

@test "dr_wsl_net_mode: a commented-out mode is not a mode" {
    load_helpers
    wslconfig '[wsl2]
# networkingMode=mirrored
; networkingMode=bridged
'
    run dr_wsl_net_mode
    [ "$status" -eq 0 ]
    [ "$output" = "default" ]
}

@test "dr_wsl_net_mode: returns 2 if Draugr cannot find the user profile" {
    # This is the CI answer, and the answer on any host without cmd.exe.
    load_helpers
    eval '_dr_wslconfig() { return 1; }'
    run dr_wsl_net_mode
    [ "$status" -eq 2 ]
    [ "$output" = "unknown" ]
}

@test "dr_wsl_portproxy: no rules is 0, and a clean host prints only a newline" {
    load_helpers
    run dr_wsl_portproxy
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dr_wsl_portproxy: a rule is 1, and the lines are printed for the reader" {
    export DR_MOCK_PORTPROXY=rules
    load_helpers
    run dr_wsl_portproxy
    [ "$status" -eq 1 ]
    [[ "$output" == *"11435"* ]]
    [[ "$output" == *"172.19.192.26"* ]]
}

@test "dr_wsl_portproxy: returns 2 if netsh fails" {
    export DR_MOCK_PORTPROXY=broken
    load_helpers
    run dr_wsl_portproxy
    [ "$status" -eq 2 ]
    [ -z "$output" ]
}

@test "dr_wsl_portproxy: a missing netsh.exe answers 2, held by the source" {
    # There is no lever for "netsh.exe is not on this machine": the mock is on
    # PATH for every test, which is the point of it, so the CI runner and this
    # host must answer the same. The shape is held here instead, as the claude
    # quiesce probe is in tests/mem.bats.
    cd "$DR_ROOT" || return 1
    grep -q 'command -v netsh.exe >/dev/null 2>&1 || return 2' lib/common.sh
}

# --- stale host ports ------------------------------------------------------
#
# If a binding changes, --only must close the old recorded port. Opening
# the new port alone leaves the old service reachable from the mound.

@test "dr-reach --only: opens what is named" {
    run dr-reach wsl --only 11434
    [ "$status" -eq 0 ]
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:11434" "$DR_MOCK_LOG"
}

@test "dr-reach --only: closes a port Draugr opened and the project dropped" {
    # The first call records 11434 as a port this configuration asked for.
    dr-reach wsl --only 11434
    : > "$DR_MOCK_LOG"
    # The binding now means a different number, so the list does too.
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    run dr-reach wsl --only 11435
    [ "$status" -eq 0 ]
    [[ "$output" == *"is no longer in this project configuration"* ]]
    grep -q "policy rm network --sandbox $SANDBOX --id rule-0" "$DR_MOCK_LOG"
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:11435" "$DR_MOCK_LOG"
}

@test "dr-reach --only: with no ports it closes everything it opened" {
    dr-reach wsl --only 11434
    : > "$DR_MOCK_LOG"
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    # dr-up passes an empty list when the project removes DRAUGR_WSL_REACH.
    # That list requests that Draugr close every recorded port.
    run dr-reach wsl --only
    [ "$status" -eq 0 ]
    grep -q "policy rm network --sandbox $SANDBOX --id rule-0" "$DR_MOCK_LOG"
}

@test "dr-reach --only: a port opened by hand is reported, never closed" {
    # A manual rule can look the same as a rule from configuration.
    # Use the port record to distinguish them and leave manual rules open.
    export DR_MOCK_ADHOC="172.19.192.26:9999"
    run dr-reach wsl --only 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"does not ask for"* ]]
    [[ "$output" == *"9999"* ]]
    ! grep -q "policy rm" "$DR_MOCK_LOG"
}

@test "dr-reach --only: a port that is asked for again is left alone" {
    dr-reach wsl --only 11434
    : > "$DR_MOCK_LOG"
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    run dr-reach wsl --only 11434
    [ "$status" -eq 0 ]
    [[ "$output" == *"already open"* ]]
    ! grep -q "policy rm" "$DR_MOCK_LOG"
}

@test "dr-reach --close: the record forgets a port that was closed" {
    dr-reach wsl --only 11434
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    dr-reach wsl --close 11434
    : > "$DR_MOCK_LOG"
    unset DR_MOCK_ADHOC
    # Once an explicit close removes the record, --only has nothing to close.
    run dr-reach wsl --only
    [ "$status" -eq 0 ]
    [[ "$output" != *"is no longer in this project configuration"* ]]
}

# A REPORTED FAILURE THAT NOBODY WILL EVER RETRY is worse than a failure: the
# port is still allowed, the record no longer claims it, and the next dr-up
# skips the side because the configured list and the record are both empty. The
# explicit --close path keeps the record in that case, by calling _forget_port
# only on success, and the reconcile has to agree with it.
@test "dr-reach --only: a port it failed to close stays in the record" {
    dr-reach wsl --only 11434
    : > "$DR_MOCK_LOG"
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    # The listing must succeed or the removal is never attempted.
    export DR_MOCK_FAIL_AT="policy rm"
    run dr-reach wsl --only
    [ "$status" -ne 0 ]
    [[ "$output" == *"NOT closed"* ]]

    load_helpers
    run dr_reach_recorded wsl "$SANDBOX"
    [[ "$output" == *11434* ]]
}

@test "dr-reach --only: the retry really happens on the next run" {
    # The consequence of the test above, end to end: the record is what makes a
    # second attempt possible at all.
    dr-reach wsl --only 11434
    export DR_MOCK_ADHOC="172.19.192.26:11434"
    export DR_MOCK_FAIL_AT="policy rm"
    run dr-reach wsl --only
    [ "$status" -ne 0 ]

    unset DR_MOCK_FAIL_AT
    : > "$DR_MOCK_LOG"
    run dr-reach wsl --only
    [ "$status" -eq 0 ]
    grep -q "policy rm network --sandbox $SANDBOX" "$DR_MOCK_LOG"
}

# --- the record that dr-hostport wrote --------------------------------------

# $DR_RUN_DIR is under $XDG_STATE_HOME and not under /run, so a record written
# before the rename is still on disk after any number of reboots. The rules it
# describes are still in the sandbox policy too. If nothing reads it, Draugr has
# applied rules it no longer admits to, and the port stays open through every
# later change.
@test "dr-reach --only: the record dr-hostport wrote is still owned" {
    load_helpers
    local legacy
    legacy=$(dr_reach_record_legacy "$SANDBOX")
    mkdir -p "${legacy%/*}"
    printf '11434\n' > "$legacy"
    # The new path must be absent, or this tests the ordinary case.
    [ ! -f "$(dr_reach_record wsl "$SANDBOX")" ]

    export DR_MOCK_ADHOC="172.19.192.26:11434"
    # The project asks for nothing now, so everything recorded must close.
    run dr-reach wsl --only
    [ "$status" -eq 0 ]
    [[ "$output" == *"is no longer in this project configuration"* ]]
    grep -q "policy rm network --sandbox $SANDBOX --id rule-0" "$DR_MOCK_LOG"

    # And the carry-forward happens once: the old file is gone afterwards.
    [ ! -f "$legacy" ]
}

@test "dr-reach: the legacy record is read for wsl and never for win" {
    # The retired key only ever opened the WSL machine. Reading its record for
    # the Windows side would invent an ownership claim that never existed, and
    # could close a Windows rule somebody else made.
    load_helpers
    local legacy
    legacy=$(dr_reach_record_legacy "$SANDBOX")
    mkdir -p "${legacy%/*}"
    printf '18022\n' > "$legacy"

    run dr_reach_recorded win "$SANDBOX"
    [ -z "$output" ]
    run dr_reach_recorded wsl "$SANDBOX"
    [[ "$output" == *18022* ]]

    dr_reach_has_record wsl "$SANDBOX"
    ! dr_reach_has_record win "$SANDBOX" || return 1
}

@test "dr-up decides to skip a side with dr_reach_has_record" {
    # Structural, because the loop in dr-up needs a mound to run. A `-s` test on
    # dr_reach_record cannot see the legacy file, so the skip and the reconcile
    # would disagree about whether anything is owned.
    grep -q 'dr_reach_has_record "$_side" "$DRAUGR_SANDBOX"' "$DR_ROOT/bin/dr-up"
    ! grep -q '\[ -s "$(dr_reach_record ' "$DR_ROOT/bin/dr-up" || return 1
}

@test "dr-reach --close: reaches the rule with a name unresolved" {
    # Remove the binding while the project still refers to @db.
    # A close by number must work even though an open needs the binding.
    printf 'DRAUGR_WSL_REACH="@db"\n' > "$REPO/.draugr.conf"
    dr_load_common
    dr_trust_add "$REPO/.draugr.conf"
    export DR_MOCK_ADHOC="172.19.192.26:5432"

    run dr-reach wsl --close 5432
    [ "$status" -eq 0 ]
    grep -q "policy rm network --sandbox $SANDBOX --id rule-0" "$DR_MOCK_LOG"
}

@test "dr-reach: an OPEN still refuses while a name is unresolved" {
    # Opening a port still requires the names to resolve.
    printf 'DRAUGR_WSL_REACH="@db"\n' > "$REPO/.draugr.conf"
    dr_load_common
    dr_trust_add "$REPO/.draugr.conf"
    run dr-reach wsl 5432
    [ "$status" -ne 0 ]
    ! grep -q "policy allow" "$DR_MOCK_LOG"
}

# --- the win side, which is a different machine -----------------------------
#
# Every test above is about the wsl side, which is what this command used to be.
# These are about the half that did not exist: a port on WINDOWS, at its
# 127.0.0.1, which no version of dr-hostport could reach. The rule for it names
# no address, so none of the staleness machinery applies to it, and that is the
# point rather than an omission.

@test "dr-reach win: the rule names localhost, not an address" {
    run dr-reach win 18022
    [ "$status" -eq 0 ]
    grep -q "policy allow network --sandbox $SANDBOX localhost:18022" "$DR_MOCK_LOG"
    # It must NOT write the WSL address: that is the other machine.
    ! grep -q "policy allow network --sandbox $SANDBOX 172" "$DR_MOCK_LOG" || return 1
}

@test "dr-reach wsl: the rule names the address, not localhost" {
    run dr-reach wsl 11434
    [ "$status" -eq 0 ]
    grep -q "policy allow network --sandbox $SANDBOX 172.19.192.26:11434" "$DR_MOCK_LOG"
    ! grep -q "localhost:11434" "$DR_MOCK_LOG" || return 1
}

# THE MACHINE IS NEVER GUESSED. A port with no side is the one mistake this
# command exists to prevent, so it is a refusal that names both answers.
@test "dr-reach: a port with no machine is refused, and names both" {
    run dr-reach 18022
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs the machine first"* ]]
    [[ "$output" == *"dr-reach win"* ]]
    [[ "$output" == *"dr-reach wsl"* ]]
    # Nothing was written for either machine.
    ! grep -q "policy allow" "$DR_MOCK_LOG" || return 1
}

@test "dr-reach: --close and --only also need the machine" {
    run dr-reach --close 18022
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs the machine first"* ]]
    run dr-reach --only 18022
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs the machine first"* ]]
}

# ONE SIDE'S RECONCILE MUST NOT TOUCH THE OTHER'S PORTS. The two sides keep
# separate records for exactly this: a shared record would make each --only a
# danger to the other side, and dr-up runs both on every start.
@test "dr-reach: a reconcile on one side leaves the other side's record alone" {
    load_helpers
    dr_reach_record_set win "$SANDBOX" 18022
    dr_reach_record_set wsl "$SANDBOX" 11434

    run dr-reach wsl --only 11434
    [ "$status" -eq 0 ]
    [ "$(dr_reach_recorded win "$SANDBOX")" = 18022 ]

    # And the other way round.
    run dr-reach win --only 18022
    [ "$status" -eq 0 ]
    [ "$(dr_reach_recorded wsl "$SANDBOX")" = 11434 ]
}

@test "dr-reach: an empty --only on one side closes only that side" {
    load_helpers
    dr_reach_record_set win "$SANDBOX" 18022
    dr_reach_record_set wsl "$SANDBOX" 11434

    run dr-reach wsl --only
    [ "$status" -eq 0 ]
    # The win record survives, because this run was not about Windows.
    [ "$(dr_reach_recorded win "$SANDBOX")" = 18022 ]
    [ -z "$(dr_reach_recorded wsl "$SANDBOX")" ]
}

# The loopback advice is about the WSL machine, where the mound reaches an
# ADDRESS and 0.0.0.0 is the fix. On the win side the service is on Windows,
# `ss` here would answer about the wrong machine, and reaching Windows
# 127.0.0.1 through the mound's proxy is the design.
@test "dr-reach win: no 0.0.0.0 advice, because that is the wrong machine" {
    # The same fixture that makes the wsl side warn. On that side this exact
    # value produces "listens only on loopback"; here it must produce nothing.
    export DR_MOCK_LISTEN="127.0.0.1:18022"
    run dr-reach win 18022
    [ "$status" -eq 0 ]
    [[ "$output" != *"0.0.0.0"* ]]
    [[ "$output" != *"loopback"* ]]
}

# THE SAME PORT ON BOTH MACHINES is the case that catches a shared matcher, and
# it is not far-fetched: 18022 on Windows is the forge, and a tunnel in WSL can
# use the same number. The fixture numbers rules in the order it is given them.
@test "dr_reach_rules: a win rule and a wsl rule on one port are never confused" {
    export DR_MOCK_ADHOC="localhost:18022 172.19.192.26:18022"
    load_helpers
    run dr_reach_rules win 18022
    [ "$output" = "rule-0" ]
    run dr_reach_rules wsl 18022
    [ "$output" = "rule-1" ]
}

# And the other direction: neither side claims a rule that belongs to the other
# machine when only that one exists.
@test "dr_reach_rules: a side with no rule of its own returns nothing" {
    export DR_MOCK_ADHOC="localhost:18022"
    load_helpers
    run dr_reach_rules wsl 18022
    [ -z "$output" ]

    export DR_MOCK_ADHOC="172.19.192.26:18022"
    load_helpers
    run dr_reach_rules win 18022
    [ -z "$output" ]
}
