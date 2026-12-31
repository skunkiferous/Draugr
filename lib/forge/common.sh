# Connect Draugr in WSL to AppSandbox on Windows.
#
# AppSandbox listens on the Windows loopback. WSL can read host.json under
# %ProgramData% through /mnt/c. A test could not reach the API or SSH relay
# from WSL loopback or the Windows host address. Run the Forge helpers
# through Windows PowerShell, which can reach those Windows ports.
# shellcheck shell=bash

# Resolve symbolic links before finding probe.ps1 and the other helpers.
_dr_forge_lib=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)

# lib/common.sh reads the fixed port numbers from lib/forge/ports.conf.

# Call this before acting on DRAUGR_FORGE. Read the value after it returns.
# A command substitution would limit exit to the subshell and could let
# the caller continue with an empty VM name.
dr_forge_require_vm() {
    if [ -n "${DRAUGR_FORGE:-}" ]; then return 0; fi

    # If Draugr skipped a file, that file can hold the missing VM name.
    if [ "${#DR_UNTRUSTED[@]}" -gt 0 ]; then
        dr_error "DRAUGR_FORGE is empty. Draugr skipped the following files because they are not trusted."
        local f
        for f in "${DR_UNTRUSTED[@]}"; do
            printf '  %s%s%s\n' "$_DR_BOLD" "$f" "$_DR_OFF" >&2
        done
        printf '  One of these files can set DRAUGR_FORGE. Review it before you accept it.\n' >&2
        printf '  To accept the reviewed file, run dr-trust %s\n' "${DR_UNTRUSTED[0]}" >&2
        exit 1
    fi

    # The loader read all applicable files. Explain where to set the VM.
    dr_die "no forge is configured." \
        "Set DRAUGR_FORGE to the VM name in .draugr.conf or ~/.config/draugr/config." \
        "  DRAUGR_FORGE=layer-3-myproject" \
        "After editing a project file, review it and accept it with dr-trust." \
        "See docs/FORGE.md."
}

# Try the Windows drive path first. For files on the WSL filesystem, use
# the \\wsl.localhost path that a Windows process can open.
dr_forge_win_path() {
    local p=$1 w
    if w=$(dr_path_win "$p" 2>/dev/null); then printf '%s' "$w"; return 0; fi
    if w=$(dr_path_win_kit "$p" 2>/dev/null); then printf '%s' "$w"; return 0; fi
    dr_die "cannot find a Windows path for $p" \
        "AppSandbox needs a path that Windows can open."
}

# Read key=value lines from probe.ps1 into DR_FORGE. -File avoids the
# extra quoting needed for a -Command string through WSL. Pass --deep
# after the VM name to include the checks that reach the guest over SSH.
dr_forge_probe() {
    local vm=$1 deep=${2:-} ps args line k v
    ps=$(dr_forge_win_path "$_dr_forge_lib/probe.ps1")

    # Clear the last probe so an omitted key cannot keep a stale value.
    DR_FORGE=()

    args=(-NoProfile -ExecutionPolicy Bypass -File "$ps" "$vm")
    [ "$deep" = "--deep" ] && args+=(-Deep)

    # Parse only stdout. The caller handles an empty result.
    while IFS= read -r line; do
        case "$line" in
            *=*) k=${line%%=*}; v=${line#*=}; DR_FORGE["$k"]=$v ;;
        esac
    done < <(powershell.exe "${args[@]}" 2>/dev/null | tr -d '\r')

    [ ${#DR_FORGE[@]} -gt 0 ]
}

# Check whether file transfers can reach this VM. lib/common.sh loads this
# helper on demand. Read probe.ps1 directly because the caller need not
# declare DR_FORGE. If Windows or the probe path is unavailable, return 1
# so the caller can report the failure.
dr_forge_far_end_running() {
    local vm=$1 ps line running='' pin=''
    command -v powershell.exe >/dev/null 2>&1 || return 1
    ps=$(dr_path_win "$_dr_forge_lib/probe.ps1" 2>/dev/null) ||
        ps=$(dr_path_win_kit "$_dr_forge_lib/probe.ps1" 2>/dev/null) || return 1
    # Read the VM state and port assignment from the same probe.
    while IFS= read -r line; do
        case "$line" in
            vm_running=*) running=${line#*=} ;;
            fwd_vm=*)     pin=${line#*=} ;;
        esac
    done < <(powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" "$vm" 2>/dev/null | tr -d '\r')
    # Explain the VM-specific failure before the caller reports that its
    # transfer target is unavailable.
    if [ "$running" != yes ]; then
        dr_warn "the Forge VM '$vm' is not running."
        dr_info "  Start it with dr-forge up."
        return 1
    fi

    # Every Forge SSH alias resolves to host.docker.internal on the pinned
    # SSH port. The SSH connection reaches the VM named by the tunnel
    # supervisor. A test of a stopped VM once ran a command in the VM that
    # held that port.
    # Require the VM name from the supervisor before allowing file transfers.
    # A mound alias uses sbx ssh proxy %n and passes the mound name to sbx.
    case "$pin" in
        '')
            dr_warn "'$vm' is running, but no SSH tunnel listens on port $_DR_FORGE_SSH_PORT."
            dr_info "  Run dr-forge up to start the tunnel."
            return 1 ;;
        unreadable)
            dr_warn "Draugr cannot tell which VM uses 127.0.0.1:$_DR_FORGE_SSH_PORT."
            dr_info "  The transfer stopped because the tunnel could lead to another guest."
            dr_info "  Run dr-forge up to start the tunnel for the configured VM."
            return 1 ;;
    esac
    # Windows compares the VM names without regard to case.
    if [ "${pin,,}" != "${vm,,}" ]; then
        dr_warn "'$vm' is running, but 127.0.0.1:$_DR_FORGE_SSH_PORT serves '$pin'."
        dr_info "  Run DRAUGR_FORGE=$vm dr-forge up to point the tunnel to '$vm'."
        return 1
    fi
    return 0
}

# dr-setup writes one Host *.forge block for all Forge SSH aliases.
dr_forge_alias_host() { printf '%s.forge' "$1"; }

# Read the effective SSH configuration without connecting. ssh -G resolves
# Host, Match, and Include. If nothing defines the alias, ssh reports the
# original name and no proxy.
dr_forge_ssh_alias() {
    local vm=$1 line
    command -v ssh >/dev/null 2>&1 || return 1
    while IFS= read -r line; do
        case "$line" in
            hostname\ *|port\ *|user\ *|proxycommand\ *|proxyjump\ *|identityfile\ *)
                printf '%s\n' "$line" ;;
        esac
    done < <(ssh -G "$(dr_forge_alias_host "$vm")" 2>/dev/null)
}

# Test the connection from WSL through the mound and Windows SSH tunnel.
dr_forge_alias_works() {
    local vm=$1 out
    command -v ssh >/dev/null 2>&1 || return 1
    # Use a key alias per VM because all guests share one port. Otherwise
    # a different guest can give "REMOTE HOST IDENTIFICATION HAS CHANGED".
    out=$(ssh -o BatchMode=yes -o ConnectTimeout=25 -o StrictHostKeyChecking=accept-new \
              -o "HostKeyAlias=draugr-$vm" \
              "$(dr_forge_alias_host "$vm")" 'cmd /c echo DRAUGR_WSL_OK' 2>/dev/null) || return 1
    case "$out" in *DRAUGR_WSL_OK*) return 0 ;; esac
    return 1
}

# Use the fallback for an absent or empty probe value.
dr_forge_fact() {
    local k=$1 fallback=${2:-}
    printf '%s' "${DR_FORGE[$k]:-$fallback}"
}

# Join the command and its arguments with spaces to form one PowerShell
# command line. Pass it as UTF-16LE base64 to protect the quotes across
# WSL, PowerShell, and SSH. See lib/forge/guest.ps1.
#
# An encoded command can return 0 after a command fails. Clear the last
# native status, then capture both the cmdlet status and the native exit
# code before another statement can replace them.
dr_forge_exec() {
    local vm=$1; shift
    local cmd="$*" ps pre post wrapped b64

    command -v iconv >/dev/null 2>&1 || dr_die "Install iconv to encode the guest command."
    command -v base64 >/dev/null 2>&1 || dr_die "Install base64 to encode the guest command."
    ps=$(dr_forge_win_path "$_dr_forge_lib/guest.ps1")

    # Keep PowerShell variables for expansion inside the guest.
    pre=$(cat <<'DR_PS_PRE'
$ProgressPreference = 'SilentlyContinue'
# PowerShell can serialize cmdlet errors as CLIXML when stderr is not a
# console. -OutputFormat Text does not change that. Collect the errors
# and write their text to stderr after the command output.
$ErrorActionPreference = 'SilentlyContinue'
$global:LASTEXITCODE = 0
$Error.Clear()
DR_PS_PRE
)
    post=$(cat <<'DR_PS_POST'
$ok = $?; $code = $LASTEXITCODE
if ($Error.Count) { for ($i = $Error.Count - 1; $i -ge 0; $i--) { [Console]::Error.WriteLine($Error[$i].ToString()) } }
if ($code) { exit $code }
if (-not $ok) { exit 1 }
exit 0
DR_PS_POST
)
    wrapped=$(printf '%s\n%s\n%s\n' "$pre" "$cmd" "$post")
    # Strip line breaks without using the GNU base64 -w option.
    b64=$(printf '%s' "$wrapped" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n')

    # Keep both output streams from the guest.
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" \
        -Mode exec -Vm "$vm" -Encoded "$b64"
}

# Copy through the guest SSH relay. Convert the host path for Windows.
# Use the guest path as supplied. If a pull destination is new, resolve
# its existing parent and append the file name.
dr_forge_copy() {
    local vm=$1 mode=$2 src=$3 dst=$4
    local ps lwin remote dir base
    ps=$(dr_forge_win_path "$_dr_forge_lib/guest.ps1")

    # Resolve the full host path first. The WSL UNC form needs a slash
    # between the distribution and the path. The earlier bug joined the
    # two names even though the relative file existed.
    if [ "$mode" = push ]; then
        [ -e "$src" ] || dr_die "cannot push $src because the source is missing."
        src=$(readlink -f "$src")
        lwin=$(dr_forge_win_path "$src")
        remote=$dst
    else
        remote=$src
        dir=$(dirname "$dst")
        base=$(basename "$dst")
        [ -d "$dir" ] || dr_die "cannot pull into $dst because $dir is not a directory."
        # Resolve the parent because the destination can be a new file.
        dir=$(readlink -f "$dir")
        lwin="$(dr_forge_win_path "$dir")\\$base"
    fi

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" \
        -Mode "$mode" -Vm "$vm" -Local "$lwin" -Remote "$remote"
}

# Manage keys through the VM's own relay. The pinned port serves the mound's
# SSH session, while key management addresses the selected VM directly.
#
# Keep the PowerShell exit status so dr_forge_guest_mound_keys can distinguish
# an empty list from a failed query. Remove carriage returns in Bash. A pipe
# to tr can hide a failure unless the caller sets pipefail.
dr_forge_key() {
    local vm=$1 verb=$2 name=$3 public_file=${4:-} flag=${5:-} ps out rc=0
    local args=()
    ps=$(dr_forge_win_path "$_dr_forge_lib/guest.ps1") || return 1
    if [ -n "$name" ]; then args+=(-KeyComment "$name"); fi
    # One optional switch, such as -ReplaceOnly. Empty adds no argument.
    if [ -n "$flag" ]; then args+=("$flag"); fi
    if [ -n "$public_file" ]; then
        local win_file
        win_file=$(dr_forge_win_path "$public_file") || return 1
        args+=(-Local "$win_file")
    fi
    out=$(powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" \
        -Mode "key-$verb" -Vm "$vm" "${args[@]}") || rc=$?
    [ -z "$out" ] || printf '%s\n' "${out//$'\r'/}"
    return "$rc"
}

# Generate the key in the mound, install its SSH alias, and authorize
# only the public key in the guest.
#
# sbx 0.53 images for Claude Code and Codex supplied flock, GNU mv -T,
# mktemp, awk, ssh-keygen, and ssh -G. The tests use dash for the guest
# snippets, as the mound does. If you add command checks, test each tool
# separately. dash can report only the first name in a multi-name query.
dr_forge_mound_key_add() (
    # dr-up and dr-forge up pass --replace-only to update existing entries.
    # Only an explicit dr-forge key add can create one.
    local replace_only=
    if [ "${1:-}" = --replace-only ]; then replace_only=-ReplaceOnly; shift; fi
    local vm=$1 mound=$2 public_line public_file public_body snippet
    dr_simple_name "$mound" || dr_die "invalid mound name: '$mound'"
    # Keep the WSL command aliases unambiguous.
    case "$mound" in
        draugr-forge-wsl|draugr_forge_wsl)
            dr_die "'$mound' is reserved for an existing forge key." ;;
    esac
    # Check BOTH prerequisites before dying. Checking them one at a time sent
    # the caller round a circle: this command said "run dr-up", the next run
    # said "run dr-forge up", and by then the mound was down again, so the
    # third run printed the first message.
    #
    # Report the fix as forge first, then mound. That order holds whether or
    # not starting the Forge VM stops the mound: dr-up on a mound that already
    # runs reports "already running" and changes nothing, so the pair is safe
    # either way and the advice rests on no unmeasured claim.
    local mound_up=0 forge_up=0 forge_msg=''
    [ "$(dr_sandbox_state "$mound")" = running ] && mound_up=1
    # Capture the reason instead of letting it print. The helper reports four
    # different faults, three of them about the SSH tunnel and unrelated to the
    # mound, so its own message is the right one whenever the mound is up. Only
    # when both ends are down is it replaced by the combined line below.
    forge_msg=$(dr_forge_far_end_running "$vm" 2>&1) && forge_up=1
    if [ "$mound_up" = 0 ] && [ "$forge_up" = 0 ]; then
        dr_die "dr-forge key add needs the Forge VM '$vm' and the mound '$mound'; neither runs." \
            "Start both, in this order, as one line:" \
            "  dr-forge up && dr-up"
    elif [ "$mound_up" = 0 ]; then
        dr_die "the mound '$mound' is not running." \
            "The Forge VM '$vm' is up, so this is the only step left:" \
            "  dr-up"
    elif [ "$forge_up" = 0 ]; then
        # The mound is up, so the helper's own reason is the whole story.
        [ -z "$forge_msg" ] || printf '%s\n' "$forge_msg" >&2
        exit 1
    fi
    # Use the SSH port from ports.conf in the mound template.
    snippet=$(sed -e "s|@SSH_PORT@|$_DR_FORGE_SSH_PORT|" \
        "$DRAUGR_SHARE/ssh-config-forge-mound.snippet") || exit 1
    case "$snippet" in
        *@[A-Z]*[A-Z]@*) dr_die "ssh-config-forge-mound.snippet has an unfilled placeholder." \
            "$(printf '%s' "$snippet" | grep -o '@[A-Z_][A-Z_]*@' | sort -u | tr '\n' ' ')" ;;
    esac

    # Lock key creation in the mound and read the public key over sbx exec.
    # shellcheck disable=SC2016
    public_line=$(dr_sbx exec "$mound" -- sh -ec '
        umask 077
        mkdir -p "$HOME/.ssh"
        chmod 700 "$HOME/.ssh"
        key="$HOME/.ssh/draugr_forge"
        exec 9>"$key.lock"
        flock 9
        if [ ! -e "$key" ] && [ ! -L "$key" ]; then
            ssh-keygen -q -t ed25519 -N "" -C "$1" -f "$key" </dev/null
        fi
        # An existing private key without its public file needs repair.
        if [ ! -f "$key.pub" ] || [ -L "$key.pub" ]; then
            echo "The Forge public key in the mound must be a regular file." >&2
            exit 1
        fi
        cat "$key.pub"
    ' sh "$mound" | tr -d '\r') || dr_die "could not read the public key from '$mound'."

    # Accept only an Ed25519 public key with the expected mound name.
    local public_pattern='^ssh-ed25519 (AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43}) '
    if ! [[ "$public_line" =~ $public_pattern ]] ||
        [ "$public_line" != "ssh-ed25519 ${BASH_REMATCH[1]} $mound" ]; then
        dr_die "the mound did not return a single Ed25519 public key for '$mound'."
    fi
    public_body=${BASH_REMATCH[1]}

    public_file=$(mktemp) || exit 1
    # shellcheck disable=SC2064  # the file belongs to this subshell
    trap "rm -f -- $(printf '%q' "$public_file")" EXIT
    printf 'ssh-ed25519 %s draugr-mound:%s\n' "$public_body" "$mound" > "$public_file" || exit 1

    # All expansions in the script and its awk program happen in the mound.
    # shellcheck disable=SC2016
    dr_sbx exec "$mound" -- sh -ec '
        umask 077
        config="$HOME/.ssh/config"
        tmp=$(mktemp "$config.draugr.XXXXXX")
        trap '\''rm -f -- "$tmp"'\'' EXIT
        # Host * restores the scope of any original global directives. Put
        # the managed block first because SSH uses the first value it reads.
        printf "%s\nHost *\n" "$1" > "$tmp"
        if [ -f "$config" ]; then
            awk '\''
                /^# >>> draugr mound forge \(managed\) >>>$/ { skip = 1 }
                /^# <<< draugr mound forge \(managed\) <<<$/ { skip = 0; reset = 1; next }
                reset { reset = 0; if ($0 == "Host *") next }
                !skip { print }
            '\'' "$config" >> "$tmp"
        fi
        ssh -G -F "$tmp" "$2" </dev/null >/dev/null
        mv -fT -- "$tmp" "$config"
    ' sh "$snippet" "$(dr_forge_alias_host "$vm")" || dr_die \
        "could not install SSH config in '$mound'. Draugr stopped before authorizing a key."

    dr_forge_key "$vm" add "$mound" "$public_file" "$replace_only" || exit "$?"
    dr_ok "In '$mound', connect with: ssh $(dr_forge_alias_host "$vm")"
    dr_info 'Draugr transferred only the public key.'
)

# dr_forge_project_reaches_ssh looks for the Forge SSH port in the
# space-separated Windows ports in DRAUGR_WIN_REACH. Skip the startup probe
# for projects without that port.
#
# Keep braces around the variable before [[:space:]] to avoid an array
# subscript (ShellCheck SC1087).
#
# A rebuild loses routes added with dr-reach win <port>. Declare the port in
# the project configuration so dr-up can restore it. See docs/FORGE.md.
dr_forge_project_reaches_ssh() {
    [[ " ${DRAUGR_WIN_REACH:-} " =~ [[:space:]]${_DR_FORGE_SSH_PORT}[[:space:]] ]]
}

# dr_forge_mound_key_probe <mound> reads the SSH configuration in one sbx
# call. It prints key=yes|no and mux=yes|no. If the mound does not answer,
# return 1. A failed query cannot establish that the key is missing.
#
# Older configurations open a new connection and repeat SSH authentication and
# socat setup for each command. dr-forge key add updates the block and keeps
# the key.
#
# Look for ControlPath with %n. With %C, all *.forge names share a hash and a
# command can reach the wrong guest.
dr_forge_mound_key_probe() {
    local mound=$1 out
    # shellcheck disable=SC2016  # $HOME belongs to the mound
    out=$(dr_sbx exec "$mound" -- sh -c '
        if test -f "$HOME/.ssh/draugr_forge" && test -f "$HOME/.ssh/draugr_forge.pub"; then
            echo key=yes
            # The second field holds the public key data. Use read because a
            # single quote ends this shell string on the host. An empty value
            # means that the caller cannot compare the keys.
            read -r _kt _kb _krest < "$HOME/.ssh/draugr_forge.pub" || true
            echo "body=$_kb"
        else
            echo key=no
        fi
        if grep -qF "ControlPath ~/.ssh/cm-%n" "$HOME/.ssh/config" 2>/dev/null; then
            echo mux=yes
        else
            echo mux=no
        fi
    ' sh 2>/dev/null) || return 1
    # Match complete lines. An error message or mock can echo the script and
    # include key=yes. Allow a startup notice before the results.
    case $'\n'"$out"$'\n' in
        *$'\n'key=yes$'\n'*|*$'\n'key=no$'\n'*) printf '%s\n' "$out" ;;
        *) return 1 ;;
    esac
}

# dr_forge_guest_mound_keys <vm> prints <mound><tab><key body> for each
# managed entry in authorized_keys. The guest entry can outlive the mound.
# Compare the public key data because another key can have the same name.
#
# If the guest does not answer, return 1. An empty list means the guest has no
# managed entries.
dr_forge_guest_mound_keys() {
    local vm=$1 out
    # Use key-mounds because key-list omits the public key data.
    out=$(dr_forge_key "$vm" mounds '' 2>/dev/null) || return 1
    # Ignore malformed lines. Only a valid entry can indicate authorization.
    printf '%s\n' "$out" |
        sed -n '/^[A-Za-z0-9_.+][A-Za-z0-9_.+-]*\t[A-Za-z0-9+/=]\{1,\}$/p'
}

# dr_forge_mound_key_state <vm> <mound> [guest list] prints state=<word>. If
# the mound responds, it also prints mux=yes|no.
#
# healthy      Both public keys match.
# mismatched   The keys differ. Never replace either automatically.
# recreated    The guest lists the mound, but the mound lacks its key.
# revoked      The mound has a key but the guest has no entry.
# none         Neither side has a key for this mound.
# unreadable   A query failed or the key data is missing.
#
# Use the current guest entry and mound files. A separate record can become
# stale or disappear on rebuild. To examine several mounds, pass the output of
# dr_forge_guest_mound_keys as the third argument.
dr_forge_mound_key_state() {
    local vm=$1 mound=$2 probe key listed guests line held authorized
    if [ $# -ge 3 ]; then
        guests=$3
    else
        guests=$(dr_forge_guest_mound_keys "$vm") || { printf 'state=unreadable\n'; return 0; }
    fi
    probe=$(dr_forge_mound_key_probe "$mound") || { printf 'state=unreadable\n'; return 0; }
    case "$probe" in *key=yes*) key=yes ;; *) key=no ;; esac

    # Read the key data in a loop. With pipefail, a pipe to head -1 can report
    # a failed read when the writer receives SIGPIPE.
    held=
    while IFS= read -r line; do
        case "$line" in body=*) held=${line#body=}; break ;; esac
    done <<EOF
$probe
EOF

    # Match the entire name so web cannot match web-api.
    authorized=
    listed=no
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in
            "$mound"$'\t'*) listed=yes; authorized=${line#*$'\t'}; break ;;
        esac
    done <<EOF
$guests
EOF

    if [ "$listed" = yes ] && [ "$key" = yes ]; then
        # Compare the public keys only if both sides have an entry. If the
        # data is missing, we cannot tell whether the keys match.
        if [ -z "$held" ]; then
            printf 'state=unreadable\n'
        elif [ "$held" = "$authorized" ]; then
            printf 'state=healthy\n'
        else
            printf 'state=mismatched\n'
        fi
    elif [ "$listed" = yes ]; then
        printf 'state=recreated\n'
    elif [ "$key" = yes ]; then
        printf 'state=revoked\n'
    else
        printf 'state=none\n'
    fi
    case "$probe" in *mux=yes*) printf 'mux=yes\n' ;; *) printf 'mux=no\n' ;; esac
}

# Forge operations run in WSL and call Windows PowerShell over interop.
dr_forge_require_windows() {
    command -v powershell.exe >/dev/null 2>&1 || dr_die \
        "cannot reach Windows because powershell.exe is missing from PATH." \
        "The forge is an AppSandbox VM on Windows. dr-forge must run in WSL on that host." \
        "In WSL, enable Windows interop and make sure that /mnt/c/Windows/System32 is on PATH."
}

# Pass the mode, VM, and remaining arguments to vm.ps1. Show progress
# during waits. Strip carriage returns. pipefail keeps the failure status
# of the PowerShell call.
dr_forge_vm() {
    local mode=$1 vm=$2; shift 2
    local ps
    ps=$(dr_forge_win_path "$_dr_forge_lib/vm.ps1")
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" \
        -Mode "$mode" -Vm "$vm" "$@" 2>&1 | tr -d '\r'
}

# Run the daemon operation without a VM argument. Stop the daemon before
# a layer operation that rewrites vms.cfg.
dr_forge_daemon() {
    local mode=$1
    local ps
    ps=$(dr_forge_win_path "$_dr_forge_lib/daemon.ps1")
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" -Mode "$mode" 2>&1 | tr -d '\r'
}

# Let the caller inspect the VM and its disk before asking to remove it.
dr_forge_rm_vm() {
    local mode=$1 vm=$2
    local ps
    ps=$(dr_forge_win_path "$_dr_forge_lib/rm.ps1")
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" \
        -Mode "$mode" -Vm "$vm" 2>&1 | tr -d '\r'
}

# Pass the VM and setup arguments to init.ps1.
dr_forge_init_vm() {
    local vm=$1; shift
    local ps
    ps=$(dr_forge_win_path "$_dr_forge_lib/init.ps1")
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" -Vm "$vm" "$@" 2>&1 | tr -d '\r'
}

# The caller can inspect the baseline before rollback. See the snapshot
# limits in docs/FORGE.md and the header of snap.ps1.
dr_forge_snap() {
    local mode=$1 vm=$2; shift 2
    local ps
    ps=$(dr_forge_win_path "$_dr_forge_lib/snap.ps1")
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps" \
        -Mode "$mode" -Vm "$vm" "$@" 2>&1 | tr -d '\r'
}

# tunnel.ps1 forwards guest proxy port 3128 to the host port
# _DR_FORGE_PROXY_PORT from ports.conf.

# Identify a gateway by the host port declared in DRAUGR_WIN_PUBLISH.
# This works when the mound is stopped. dr-dep up starts any dependencies
# listed by a project, including its gateway.
dr_forge_publishes_proxy() {
    local entry
    local -a list
    # Split the configured list without expanding wildcards. Each entry
    # has the form [addr:]hostport:moundport.
    read -ra list <<< "${DRAUGR_WIN_PUBLISH:-}"
    for entry in "${list[@]+"${list[@]}"}"; do
        case "$entry" in
            "$_DR_FORGE_PROXY_PORT":*|*:"$_DR_FORGE_PROXY_PORT":*) return 0 ;;
        esac
    done
    return 1
}

# Only a trusted gateway project file can approve an export. The effective
# mount list can still take away the read-only mount that an export needs.
dr_forge_gateway_exports() {
    local repo=$1
    local -a exports
    [ -n "$DRAUGR_FORGE_EXPORTS" ] || return 0
    case "${DR_ORIGIN[DRAUGR_FORGE_EXPORTS]}" in
        "$repo/.draugr.conf"|"$repo/.draugr.local.conf")
            read -ra exports <<< "$DRAUGR_FORGE_EXPORTS"
            printf '%s\n' "${exports[@]}"
            ;;
        *) dr_warn "ignoring DRAUGR_FORGE_EXPORTS from ${DR_ORIGIN[DRAUGR_FORGE_EXPORTS]}. Approve exports in this gateway's .draugr.conf or .draugr.local.conf." ;;
    esac
}

dr_forge_gateway_ro_mounts() {
    local mount
    local -a mount_list
    read -ra mount_list <<< "$DRAUGR_MOUNTS"
    for mount in "${mount_list[@]}"; do
        case "$mount" in *:ro) printf '%s\n' "${mount%:ro}" ;; esac
    done
}

# Encode the script for Windows argument passing. Read status as the mound
# user. Apply Samba changes as root.
dr_forge_gateway_smb() {
    local encoded
    encoded=$(base64 -w0 -- "$DRAUGR_ROOT/lib/forge/gateway-shares.sh") || return 1
    if [ "${1:-}" = --status ]; then
        # shellcheck disable=SC2016
        dr_mound_sh 'script=$(printf "%s" "$1" | base64 -d) && exec bash -c "$script" bash "$2" --status' \
            "$encoded" /etc/samba/smb.conf
    else
        # shellcheck disable=SC2016
        dr_sbx exec -u root "$DRAUGR_SANDBOX" -- bash -c \
            'set -o pipefail; printf "%s" "$1" | base64 -d | bash -s -- /etc/samba/smb.conf "${@:2}"' \
            bash "$encoded" "$@"
    fi
}

# ---------------------------------------------------------------------------
# Generate the gateway from share/gateway.example/. tinyproxy accepts
# requests while the sbx policy limits the hosts it can reach. The
# gateway also holds a session open and serves any configured shares.

# List each template and its destination separated by a colon.
# create-data-only writes its own .gitignore when it creates the repository.
_DR_FORGE_GW_FILES=(
    'draugr.conf.in:.draugr.conf'
    'README.md.in:README.md'
    'kit/spec.yaml:.draugr/kit/spec.yaml'
    'hooks/post-up:.draugr/hooks/post-up'
    'kits/base/spec.yaml:kits/base/spec.yaml'
    'kits/unreal/spec.yaml:kits/unreal/spec.yaml'
)

# Set the WSL and mound paths for one host directory. Return 1 if the
# path cannot be mounted. Call directly so the variables remain set.
dr_forge_gw_path() {
    local raw=$1
    _dr_gw_wsl=$raw
    # Accept Windows and WSL forms.
    case "$raw" in
        [A-Za-z]:[\\/]*|[A-Za-z]:) _dr_gw_wsl=$(dr_path_from_win "$raw") ;;
    esac
    _dr_gw_wsl=${_dr_gw_wsl%/}
    # The mount appears at the corresponding path in the mound.
    _dr_gw_mound=$(dr_path_mound "$_dr_gw_wsl") || return 1
}

# Replace the known placeholders with Bash string substitution. The three
# port placeholders come from ports.conf, so the generated kit rule and the
# generated README never carry a second copy of a pinned number.
dr_forge_gw_render() {
    local file=$1 sandbox=$2 mounts=$3 vault=$4 scratch=$5 ports=$6 text
    text=$(cat "$file")
    text=${text//@VM@/${DRAUGR_FORGE:-}}
    text=${text//@SANDBOX@/$sandbox}
    text=${text//@MOUNTS@/$mounts}
    text=${text//@VAULT_MOUND@/$vault}
    text=${text//@SCRATCH_MOUND@/$scratch}
    text=${text//@PORTS@/$ports}
    text=${text//@SSH_PORT@/$_DR_FORGE_SSH_PORT}
    text=${text//@PROXY_PORT@/$_DR_FORGE_PROXY_PORT}
    text=${text//@VAULT_PORT@/$_DR_FORGE_VAULT_PORT}
    printf '%s\n' "$text"
}

# dr_forge_gateway_new <dir> <vault> <scratch> <force> writes configuration
# and kit files. The caller can start the mound separately.
dr_forge_gateway_new() {
    local dir=$1 vault=$2 scratch=$3 force=$4
    local tpl="$DRAUGR_SHARE/gateway.example"

    [ -d "$tpl" ] || dr_die "this checkout is missing share/gateway.example/." \
        "Restore the gateway template before running this command."

    # The generated configuration uses the selected VM name.
    dr_forge_require_vm

    # If you omit the vault, the gateway serves the proxy without SMB.
    local vault_wsl='' vault_mound='' scratch_wsl='' scratch_mound='' mounts=''
    if [ -n "$vault" ]; then
        dr_forge_gw_path "$vault" || dr_die \
            "--vault must name a directory on a Windows drive: $vault" \
            "Use the Windows or WSL spelling of the host path." \
            "/mnt/d/VaultHolder on the host is /d/VaultHolder inside the mound." \
            "For example, use /mnt/d/VaultHolder or D:\\VaultHolder."
        vault_wsl=$_dr_gw_wsl vault_mound=$_dr_gw_mound
    fi
    if [ -n "$scratch" ]; then
        dr_forge_gw_path "$scratch" || dr_die \
            "--scratch must name a directory on a Windows drive: $scratch" \
            "For example, use /mnt/d/ForgeScratch or D:\\ForgeScratch."
        scratch_wsl=$_dr_gw_wsl scratch_mound=$_dr_gw_mound
    fi

    # Protect the vault with a read-only mount. Let the guest write to scratch.
    [ -z "$vault_wsl" ]   || mounts="$vault_wsl:ro"
    [ -z "$scratch_wsl" ] || mounts="${mounts:+$mounts }$scratch_wsl"

    # Match the post-up hook. It starts SMB only when a vault is present.
    # dr-layer provision uses the SMB port to decide whether to configure
    # credentials and restart the guest. Always publish the proxy port
    # because it identifies the gateway.
    local ports="127.0.0.1:$_DR_FORGE_PROXY_PORT:8888"
    [ -z "$vault_wsl" ] || ports="$ports 127.0.0.1:$_DR_FORGE_VAULT_PORT:445"

    # Reject a nonempty directory unless it looks like an existing gateway.
    # Checking only .draugr.conf previously let the generator write into
    # an unrelated checkout without that file.
    if [ -d "$dir" ] && [ -n "$(ls -A "$dir" 2>/dev/null)" ] \
       && ! grep -qs "$_DR_FORGE_PROXY_PORT" "$dir/.draugr.conf"; then
        [ -n "$force" ] || dr_die \
            "$dir is not empty." \
            "Draugr could not find a gateway configuration that publishes 127.0.0.1:$_DR_FORGE_PROXY_PORT." \
            "If this is the intended directory, run the command with -y." \
            "  dr-forge gateway $dir -y"
    fi

    mkdir -p "$dir/.draugr/kit" "$dir/.draugr/hooks" "$dir/kits/base" "$dir/kits/unreal"

    # Avoid a second draugr- prefix in gateway names. Keep the general
    # naming function because existing mound names depend on it.
    local sandbox
    sandbox=$(dr_sandbox_name "$(cd "$dir" && pwd)")
    sandbox=${sandbox/#draugr-draugr-/draugr-}

    # Count the files written, unchanged, and kept after a difference.
    local entry src rel dst text had='' created=0 current=0
    local -a kept=()
    for entry in "${_DR_FORGE_GW_FILES[@]}"; do
        src="$tpl/${entry%%:*}"
        rel=${entry#*:}
        dst="$dir/$rel"
        [ -f "$src" ] || dr_die "the gateway template lacks ${entry%%:*}." \
            "Restore it under $tpl."

        text=$(dr_forge_gw_render "$src" "$sandbox" "$mounts" "$vault_mound" "$scratch_mound" "$ports")

        # Stop if a placeholder remains in the generated text.
        case "$text" in
            *@[A-Z]*[A-Z]@*) dr_die "this version cannot fill a gateway template placeholder." \
                "$(printf '%s' "$text" | grep -o '@[A-Z_][A-Z_]*@' | sort -u | tr '\n' ' ')" \
                "Check ${entry%%:*} against the replacements in lib/forge/common.sh." ;;
        esac

        # Skip a matching file. Require -y before replacing a changed one.
        if [ -f "$dst" ]; then
            if [ "$text" = "$(cat "$dst")" ]; then
                printf '  %-24s %salready current%s\n' "$rel" "$_DR_DIM" "$_DR_OFF" >&2
                current=$(( current + 1 ))
                continue
            fi
            if [ -z "$force" ]; then
                printf '  %-24s %skept your version%s\n' "$rel" "$_DR_YELLOW" "$_DR_OFF" >&2
                kept+=("$rel")
                continue
            fi
            had=yes
        fi

        # Command substitution removes trailing newlines. Write one back so
        # every new file ends with a complete line. The comparison above ignores
        # trailing newlines in both copies.
        printf '%s\n' "$text" > "$dst"
        # Report a replacement separately from a new file.
        if [ -n "$had" ]; then
            printf '  %-24s %s\n' "$rel" overwritten >&2
        else
            printf '  %-24s %s\n' "$rel" written >&2
        fi
        had=''
        created=$(( created + 1 ))

        # Make the generated hook executable so dr_hook can run it.
        case "$rel" in
            .draugr/hooks/post-up) chmod 755 "$dst" ;;
        esac

        # Record trust only for the configuration and hook that Draugr wrote.
        case "$rel" in
            .draugr.conf|.draugr/hooks/post-up) dr_trust_add "$dst" ;;
        esac
    done

    # Return 3 if regeneration left any edits for the caller to review.
    if [ ${#kept[@]} -gt 0 ]; then
        dr_warn "$created written, $current already current, ${#kept[@]} kept as they are."
        printf '  %sCompare those files with the template. To replace them, run:%s\n' "$_DR_DIM" "$_DR_OFF" >&2
        printf '    dr-forge gateway %s -y\n' "$dir" >&2
        return 3
    fi

    dr_ok "gateway in $dir ($created written, $current already current)"
    printf '  %sTo start the gateway, run dr-up in %s.%s\n' "$_DR_DIM" "$dir" "$_DR_OFF" >&2
    printf '  From a project that lists it in DRAUGR_REQUIRES, run dr-forge up.\n' >&2
}
