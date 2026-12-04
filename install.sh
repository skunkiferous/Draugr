#!/usr/bin/env bash
# install.sh: add the dr-* commands to PATH. You can run it again safely.
#
#   ./install.sh              link the commands into ~/.local/bin
#   ./install.sh --path       add this checkout's bin/ to PATH in ~/.bashrc
#   ./install.sh --uninstall  remove this checkout's links

# Use -e to stop on unhandled errors. Use -u to fail on an unset variable.
# With pipefail, a pipeline reports a failure even if its last command succeeds.
set -euo pipefail

# Find the installation directory from BASH_SOURCE[0]. dirname removes
# the script name. cd and pwd make the directory path absolute.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# If DRAUGR_BINDIR is unset or empty, use ~/.local/bin.
bindir=${DRAUGR_BINDIR:-$HOME/.local/bin}
mode=symlink

# --- parse the command line -------------------------------------------------
#
# Read the options one at a time. --prefix also consumes the next
# argument as its value.
while [ $# -gt 0 ]; do
    case "$1" in
        --path)      mode=path ;;
        --uninstall) mode=uninstall ;;
        --prefix)    bindir=$2; shift ;;   # consume the value too

        # Read help from the first comment block. Skip the shebang and
        # strip the comment marker, as dr_help does for other commands.
        -h|--help)
            awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
            exit 0 ;;

        # Write usage errors to stderr.
        *) printf 'install.sh: unknown option %s\n' "$1" >&2; exit 1 ;;
    esac
    shift
done

# --- find the commands to install -------------------------------------------
#
# List regular files in bin/. Strip the path so the array holds
# the command names. The quoted glob prefix keeps spaces in the path.
commands=()
for _c in "$root"/bin/*; do
    [ -f "$_c" ] && commands+=("${_c##*/}")
done

# Fail if bin/ contains no command files.
[ ${#commands[@]} -gt 0 ] || { printf 'install.sh: no commands found in %s/bin\n' "$root" >&2; exit 1; }

case "$mode" in

# --- uninstall --------------------------------------------------------------
uninstall)
    removed=0
    for c in "${commands[@]}"; do
        link="$bindir/$c"
        # Remove only links that point to commands in this checkout.
        if [ -L "$link" ] && [ "$(readlink "$link")" = "$root/bin/$c" ]; then
            rm -f "$link"
            removed=$((removed + 1))    # $(( )) is arithmetic
        fi
    done
    printf 'Removed %d symlink(s) from %s\n' "$removed" "$bindir"
    ;;

# --- PATH mode: edit ~/.bashrc instead of making symlinks -------------------
path)
    # Expand the install path now. Keep the literal $PATH so the user's
    # shell can expand it when it reads ~/.bashrc.
    line="export PATH=\"$root/bin:\$PATH\""

    # Match the entire line as text so that repeated runs add it once.
    if grep -qxF "$line" "$HOME/.bashrc" 2>/dev/null; then
        printf 'Draugr is already on PATH in ~/.bashrc.\n'
    else
        printf '\n# Draugr\n%s\n' "$line" >> "$HOME/.bashrc"
        printf 'Added this line to ~/.bashrc\n  %s\n\nRun exec bash to reload it.\n' "$line"
    fi
    ;;

# --- symlink mode (the default) ---------------------------------------------
symlink)
    mkdir -p "$bindir"
    linked=0
    skipped=0

    for c in "${commands[@]}"; do
        # Set execute permission for a checkout on a Windows drive.
        # Git may ignore this bit on that file system.
        chmod +x "$root/bin/$c"

        link="$bindir/$c"

        # Count links that already point to this checkout.
        if [ -L "$link" ] && [ "$(readlink "$link")" = "$root/bin/$c" ]; then
            skipped=$((skipped + 1))
            continue
        fi

        # Keep an existing file in place. Only replace symbolic links.
        if [ -e "$link" ] && [ ! -L "$link" ]; then
            printf 'install.sh: %s already exists. The installer only replaces symbolic links.\n' "$link" >&2
            continue
        fi

        # Create or replace the symbolic link. -n keeps ln from following
        # a link to a directory.
        ln -sfn "$root/bin/$c" "$link"
        linked=$((linked + 1))
    done

    printf 'Linked %d command(s) into %s (%d already current).\n' "$linked" "$bindir" "$skipped"

    # Match an entire PATH entry so that /opt/bin-other does not match /opt/bin.
    # Keep $PATH literal in the suggested shell command.
    # shellcheck disable=SC2016
    case ":$PATH:" in
        *":$bindir:"*) ;;   # already there, nothing to say
        # Print the single quotes around the suggested export command.
        *) printf '\n%s is missing from PATH. Add it with this command.\n  echo '\''export PATH="%s:$PATH"'\'' >> ~/.bashrc && exec bash\n' \
               "$bindir" "$bindir" ;;
    esac

    printf '\nRun dr doctor to test the setup.\n'
    ;;
esac
