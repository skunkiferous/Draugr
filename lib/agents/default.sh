# shellcheck shell=bash
#
# Default module for an agent without a dedicated adapter.
#
# This module reports unsupported features when Draugr lacks the agent's
# file layout or arguments. Attach, kits, dr-sync, dr-send, dr-data, and
# clone mode still work.
#
# Each agent module must provide these functions. tests/agents.bats checks
# each module against the definitions in this file.
#
#   dr_agent_mem_supported        0 when the memory layout of this agent is known
#   dr_agent_mem_label            the name of the agent, for use in a sentence
#   dr_agent_mem_dir <repo>       the directory in the mound that holds memory,
#                                 for reports. dr-mem creates its PARENT and
#                                 copies into it, so the two cannot drift apart
#   dr_agent_mem_survey           a directory to list when dr_agent_mem_dir is
#                                 missing, so that a wrong guess is visible
#   dr_agent_mem_present <repo>   0 when the mound holds data to export
#   dr_agent_mem_list <repo>      "<sha256>  <name>" for each copied file, with
#                                 names relative to the PACKED tree below
#   dr_agent_mem_pack <repo> <d>  collect all copied files into mound dir <d>
#   dr_agent_mem_unpack <repo> <d>  put the contents of mound dir <d> back
#   dr_agent_mem_host_dir <repo>  the memory of this repo in a HOST install of
#                                 the same agent, for `dr-mem import --from-host`.
#                                 Returns 1 when there is none
#   dr_agent_mem_host_hint <repo> where the line above looked, for the message
#                                 when it found nothing
#   dr_agent_mem_status_extra <repo>  extra `dr-mem status` sections for this
#                                 agent, with a heading, or nothing
#   dr_agent_mem_transcript_paths  the places INSIDE the packed tree that hold
#                                 the conversation itself, one glob on each
#                                 line, or nothing. A conversation is bigger
#                                 and more private than a memory, so dr-mem
#                                 prints what the export put on the host, and
#                                 the command that deletes it again
#   dr_agent_secret               the service name under which sbx stores the
#                                 credentials of this agent. 1 when unknown
#   dr_agent_signin               how to get that secret, one hint on each line.
#                                 It is for each agent, because it differs: sbx
#                                 runs the OAuth flow for some services and
#                                 refuses for others
#   dr_agent_plugin_supported     0 when this agent has a plugin library that
#                                 Draugr can build. If not, dr-plugin refuses
#   dr_agent_plugin_cache_var     the variable that sends the plugin CLI of the
#                                 agent to a library that is not its default.
#                                 Without it, Draugr cannot build a seed
#   dr_agent_plugin_seed_var      the variable that gives a session a READ-ONLY
#                                 library, for the advice that dr-plugin prints
#                                 when the configuration is not complete
#   dr_agent_plugin_cli <verb> [arg...]
#                                 the argv for one plugin operation, one word on
#                                 each line. Verbs: market-add, market-remove,
#                                 market-update, install, update, uninstall, list
#   dr_agent_plugin_attach        shell lines that put the enabled plugins in
#                                 place inside the mound, printed into the
#                                 attach file. For an agent that reads its
#                                 plugins from one fixed directory and takes no
#                                 variable naming another, so a read-only mount
#                                 alone cannot deliver them. Print nothing when
#                                 there is nothing to place
#   dr_agent_model_supported      0 when this agent can use a different endpoint,
#                                 that is, when DRAUGR_MODEL can work
#   dr_agent_model_env <url> <model> <fast>
#                                 the KEY=value lines to export into the attach
#                                 rcfile, one on each line, for those three values
#   dr_agent_session_env          the KEY=value lines to export into EVERY
#                                 attach rcfile of this agent, with or without
#                                 DRAUGR_MODEL, one on each line. Nothing if the
#                                 agent needs none. DRAUGR_ENV comes after
#                                 them, so a value that the user set wins
#   dr_agent_session_flags        the arguments of this agent that work only
#                                 if a session already exists, one on each
#                                 line. Nothing if Draugr knows none
#   dr_agent_session_present <repo>
#                                 "present", "none" or "unknown": whether the
#                                 mound holds a session that those arguments can
#                                 continue. A WORD, not an exit code, because a
#                                 failed call into the mound must not mean
#                                 "there is no session"
#   dr_agent_continue_args        the words of this agent for "resume the most
#                                 recent session", one on each line, for
#                                 DRAUGR_AGENT_CONTINUE. Nothing when Draugr
#                                 does not know them
#   dr_agent_workload_ref         what to put in sbx's agent position. sbx
#                                 accepts one of its own built-in names OR a
#                                 kit reference, and its built-in list is
#                                 fixed. An agent that sbx does not know
#                                 returns the reference that supplies it. The
#                                 default returns the agent's name, which is
#                                 what every built-in agent needs
#   dr_agent_skills_attach        shell lines that put Draugr's own skills in
#                                 the mound. sbx mounts the shared store for
#                                 its own agents, so the default prints
#                                 nothing. An agent Draugr adds gets no such
#                                 mount and has to be sent the files
#   dr_agent_command              the program to run INSIDE the mound. The
#                                 Draugr name and the program's name are the
#                                 same word for every built-in agent, so the
#                                 default returns the name. An agent Draugr
#                                 adds can ship a program called something
#                                 else and returns that instead
#   dr_agent_kit_ref              a kit this agent ALWAYS needs, beyond the
#                                 project's own. Return 1 when there is none.
#                                 dr_kit_refs appends it, as it appends the
#                                 generated Codex kit, so one list reaches
#                                 sbx, the build record and the drift report
#   dr_agent_model_setup          shell lines that prepare the agent for the
#                                 local endpoint, run in the mound at ATTACH,
#                                 before the agent starts. For an agent whose
#                                 endpoint lives in a configuration FILE that
#                                 no flag and no variable can reach. Attach is
#                                 the only moment Draugr knows the current
#                                 address of this machine, so anything written
#                                 earlier goes stale when WSL gets a new one
#   dr_agent_persona_path         where YOUR copy of this agent's persona file
#                                 belongs on the host. 1 when the agent keeps
#                                 no such file. The file need not exist: the
#                                 path is also what dr-status offers you
#   dr_agent_persona_setup        shell lines that put that file into the
#                                 mound, run at ATTACH before the agent
#                                 starts. A persona is not memory: it is
#                                 yours, it is meant to be the same in every
#                                 mound, and nothing a mound did to it should
#                                 travel back, so this pushes and never reads.
#                                 Nothing when there is no file to push
#
# pack, unpack, and list use the same directory layout. pack writes it,
# unpack reads it, and list names its files. dr-mem transfers the directory
# in both directions. Each module handles its own layout.
#
# A module can define more functions than these. See lib/agents/codex.sh. It
# has a feature flag and a database, and Claude Code has neither.

# dr-mem checks support before it transfers context. A guessed directory
# can make an import appear to work while the agent reads nothing.
dr_agent_mem_supported() { return 1; }

# $DRAUGR_AGENT is the correct label here. Draugr knows its name and nothing else.
dr_agent_mem_label() { printf '%s' "${DRAUGR_AGENT:-the agent}"; }

# The default supplies no memory path. It can report the mound home
# directory if a caller needs a place to look.
dr_agent_mem_dir()    { return 1; }
dr_agent_mem_survey() { printf '%s' "$DR_MOUND_HOME"; }

# The default implements the entire interface for callers that reach it.
# The agent lacks memory support, so pack and unpack return 1.
# import_ready can return 0 because unpack blocks the import.
dr_agent_mem_present() { return 1; }
dr_agent_mem_list()    { return 0; }
dr_agent_mem_pack()    { return 1; }
dr_agent_mem_unpack()  { return 1; }

# Filter a host source before it enters repository staging or the mound.
# The mode is store, source, or host. Unknown agents must never copy a home.
dr_agent_mem_prepare_source() { return 1; }
dr_agent_mem_import_ready() { return 0; }
dr_agent_mem_init() { return 0; }

# There is nothing to add for this agent. Draugr cannot make its status report.
dr_agent_mem_status_extra() { return 0; }

# An agent whose layout nobody tested moves nothing, so there is nothing on the
# host to name. An empty answer is correct here, and not a missing case.
dr_agent_mem_transcript_paths() { return 0; }

# sbx knows a fixed set of credential services. The name of an agent does not
# tell which service it uses. "droid" and "cursor" have their own services, and
# "opencode" has none of them. Unknown here means that dr-doctor says nothing.
# It does not recommend a secret that does not exist.
dr_agent_secret() { return 1; }

# dr_agent_signin: how to set that secret, one hint on each line.
#
# With no arguments, sbx secret set prompts for the scope and service.
# Agent modules can give more specific instructions where sbx supports
# an OAuth flow or where sign-in must happen inside the sandbox.
dr_agent_signin() {
    printf 'Sign in:  sbx secret set -g %s\n' "$1"
    printf 'Or let sbx prompt for scope and service:  sbx secret set\n'
}

# To build a plugin library, Draugr needs the agent's directory layout,
# commands, and environment variables. A dedicated module supplies these
# details. The default makes dr-plugin stop before it publishes plugin files.
dr_agent_plugin_supported() { return 1; }
dr_agent_plugin_cache_var() { return 1; }
dr_agent_plugin_seed_var()  { return 1; }
dr_agent_plugin_cli()       { return 1; }

# Most agents read a mounted library where it is mounted, so there is
# nothing to place and this prints nothing.
dr_agent_plugin_attach()    { return 0; }

# dr_model_check stops before attach if this module cannot configure the model.
# Without that check, an unsupported agent can keep using its cloud model.
dr_agent_model_supported() { return 1; }
dr_agent_model_env()       { return 1; }

# Nothing that Draugr knows of goes into the session of this agent. An empty
# answer exports nothing, so it cannot be a wrong guess.
dr_agent_session_env() { return 0; }

# Native command arguments can configure providers that do not use env vars.
dr_agent_model_args() { return 0; }
dr_agent_launch_args() { return 0; }

# The default preserves every argument, including unknown subcommands.
# shellcheck disable=SC2034  # dr-go reads the prepared array and explanation.
dr_agent_session_prepare() {
    shift
    DR_AGENT_SESSION_ARGS=("$@")
    DR_AGENT_SESSION_DROPPED=
}

# There is also no known layout on the host. Thus --from-host has nothing to
# give. The hint tells which of the two reasons it is: nothing is there, or
# nobody looked.
dr_agent_mem_host_dir()  { return 1; }
dr_agent_mem_host_hint() {
    printf 'Draugr does not know where %s keeps memory on the host.' \
        "$(dr_agent_mem_label)"
}

# The default cannot locate the agent's sessions. Return "unknown" so that
# the caller keeps the operator's arguments, including any resume argument.
dr_agent_session_flags()   { return 0; }
dr_agent_session_present() { printf 'unknown\n'; }

# Return no arguments if Draugr cannot resume sessions for this agent.
# A guessed argument can become the first prompt or an invalid flag.
# dr-doctor reports that DRAUGR_AGENT_CONTINUE has no effect for this agent.
dr_agent_continue_args() { return 0; }

# Every built-in agent is its own reference: sbx reads the name. Only an
# agent that sbx does not know needs to name a kit instead, so the default
# is the name itself and nothing changes for claude, codex and the rest.
dr_agent_workload_ref() { printf '%s' "$DRAUGR_AGENT"; }

# The program in the mound carries the agent's own name for every agent
# sbx installs, so the default is the name. An agent whose program is
# called something else returns that, or dr-go runs a name that is not
# there and the session ends with "command not found".
dr_agent_command() { printf '%s' "$DRAUGR_AGENT"; }

# sbx mounts the shared skills store into the mound for the agents it
# installs, at the path each of them reads. Nothing to do here for those.
dr_agent_skills_attach() { return 0; }

# Most agents need no kit of their own. Return 1 so dr_kit_refs appends
# nothing, which is not the same as appending an empty line.
dr_agent_kit_ref() { return 1; }

# Nothing is prepared in the mound by default. An empty answer adds no line
# to the attach file, so the session starts exactly as it does today.
dr_agent_model_setup() { return 0; }

# Most agents read their instructions from the repository, where the mount
# already puts them and Draugr has nothing to push. An agent that keeps a
# persona in its HOME instead overrides both of these.
dr_agent_persona_path()  { return 1; }
dr_agent_persona_setup() { return 0; }
