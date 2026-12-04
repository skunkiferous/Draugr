#!/usr/bin/env bash
# Print the absolute path of each file this project runs directly.
#
# The pre-commit hook uses this list to set the execute bits.
# tests/repo.bats uses the same list to check them. It includes
# commands, install.sh, mocks, CI checks, Git hooks, and ollama-proxy.
#
# A PATH lookup skips files without the execute bit. Tests can then
# call a real tool instead of a mock. This happened with tests/mocks/ssh.
# Most files under share/ are examples, so name only ollama-proxy.
set -euo pipefail

_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Globs pick up new commands, mocks, checks, and hooks.
printf '%s\n' "$_root"/bin/dr* \
              "$_root/install.sh" \
              "$_root"/tests/mocks/* \
              "$_root"/tests/*.sh \
              "$_root"/.githooks/* \
              "$_root"/share/ollama-proxy/ollama-proxy
