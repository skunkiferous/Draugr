# The `hermes-local` kit

This is the sbx kit Draugr adds when `DRAUGR_AGENT=hermes-local`. It
configures [Hermes Agent](https://github.com/NousResearch/hermes-agent) to
use a model server on your own machine.

You do not have to install or reference it. `dr-up` adds it, because the
agent module names it. It is here so you can read what Draugr puts in your
mound, and change it if you want something else.

## What it does, and what it deliberately does not

It is a **mixin**: configuration only, no image and no recipe. The workload
is `docker.io/sbx/hermes-agent`, which Docker publishes and digest-pins.

That workload is built for the cloud. It allows sixteen hosts and declares
credentials for Anthropic, OpenAI, OpenRouter and Copilot, each injected by
the sbx proxy when a matching secret is bound. A mixin cannot remove a rule
the workload declares, but in v3 a **deny wins over an allow**, so this kit
closes the model endpoints among them. That is its only capability.

**It does not write the agent's configuration.** It used to, from a
`lifecycle@1` startup command, and that was wrong: a startup command runs
with what the mound was *built* with, and a bare `DRAUGR_MODEL_URL` resolves
to this machine's current address, which changes when WSL restarts. The
address would have been stale from the next reboot with nothing to say so.

Draugr writes those four values at **attach** instead, from
`dr_agent_model_setup` in `lib/agents/hermes-local.sh`, which is the only
moment it knows the current address:

| Setting | From | Why it is written and not passed |
|---|---|---|
| `model.provider` | always `custom` | the workload pins whichever vendor secret is bound, on every start |
| `model.base_url` | `DRAUGR_MODEL_URL` | `CUSTOM_BASE_URL` is documented but not implemented in v1.0.4, and no flag carries it |
| `model.default` | `DRAUGR_MODEL` | so the file agrees with the flag |
| `model.ollama_num_ctx` | `DRAUGR_MODEL_CTX` | no environment variable and no flag sets it |

A consequence worth having: nothing about this agent depends on a kit
startup command, which on sbx 0.53 stopped running for good after a
sandboxd restart.

**It adds no allow rule.** The model endpoint is an ordinary Draugr
resource, so its allow comes from `DRAUGR_WSL_REACH` next to every other
rule the project has, where `dr-policy` shows it and `dr-up` reports when it
changes. An allow buried in here would be the one rule those commands could
not explain. The deny rules are different: they are what makes this agent
the local one rather than a project's choice.

**It declares no credential of its own**, and the ones it cannot remove are
left with nowhere to go. `github.com`, `api.github.com` and
`raw.githubusercontent.com` stay open: they are in the machine-wide sbx
defaults anyway, they are not model endpoints, and closing them would break
git inside the mound.

## Two values that are easy to get wrong

- **The provider must be spelled `custom`.** `ollama` is an alias for the
  same provider and resolves correctly at runtime, but `hermes doctor` does
  not expand the aliases and reports it as unrecognised.
- **The context window must be at least 64000.** Below that Hermes refuses
  to use tools and says why. Set `DRAUGR_MODEL_CTX` to the model's own
  `num_ctx`: with Ollama the window is allocated when the model loads, so a
  different value reloads it.

## Changing it

To change what the agent is *configured* with, edit
`lib/agents/hermes-local.sh`, not this kit. To change what it can *reach*,
edit `spec.yaml`, then check it before a failure tells you:

```bash
sbx kit validate share/hermes-local
dr-up --recreate
```

A kit change recreates the container, so `dr-up` reports the drift rather
than doing it silently.

[Agent support](../../docs/AGENT-SUPPORT.md#hermes-agent-on-a-local-model)
[The model settings](../../docs/CONFIG.md#draugr_model)
[The query-only proxy](../ollama-proxy/)
