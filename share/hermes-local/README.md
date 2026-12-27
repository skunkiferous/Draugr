# The `hermes-local` kit

When you set `DRAUGR_AGENT=hermes-local`, `dr-up` adds this kit
automatically. It lets [Hermes Agent](https://github.com/NousResearch/hermes-agent)
use a model server on your machine.

## Network access and tools

The kit is a mixin. It adds configuration to Docker's
`docker.io/sbx/hermes-agent` workload. Docker pins the image by digest.
The kit installs Python 3 and other tools. It allows access to the
Debian archives only during installation.

The workload allows 16 hosts. If you bind a matching secret, the sbx
proxy supplies credentials for Anthropic, OpenAI, OpenRouter or Copilot.
The kit adds no credentials. A mixin cannot remove existing rules.
In schema v3, deny rules take priority. The kit uses them to block
the cloud model services.

The default rules still allow `github.com`, `api.github.com` and
`raw.githubusercontent.com` for Git. To let the mound reach the local
model server, set `DRAUGR_WSL_REACH`. Run `dr-policy` to see the rule.
`dr-up` reports changes.

## Model configuration

If `DRAUGR_MODEL_URL` contains only a port, Draugr looks up the current
WSL address each time you attach. WSL can change its address on restart.
A kit startup command uses the address from creation. On sbx 0.53, these
commands also stopped running after a sandboxd restart.

Before Hermes starts, `dr_agent_model_setup` in `lib/agents/hermes-local.sh`
writes the model configuration in the mound.

| Key | Source | Reason |
|---|---|---|
| `model.provider` | `custom` | The workload can select a cloud provider on startup if you bind a vendor secret |
| `model.base_url` | `DRAUGR_MODEL_URL` | Hermes v1.0.4 ignores `CUSTOM_BASE_URL` and has no flag for the address |
| `model.default` | `DRAUGR_MODEL` | The file and the command line must select the same model |
| `model.ollama_num_ctx` | `DRAUGR_MODEL_CTX`, if set | No flag or environment variable sets the context size |

Use `custom` for the provider. Hermes accepts the alias `ollama`, but
`hermes doctor` does not recognize it. For tools, Hermes requires a
context window of at least 64,000 tokens. Set `DRAUGR_MODEL_CTX` to
the model's `num_ctx`. Ollama allocates memory when it loads the model.
A different value forces a reload.

## Change the kit

To change how Draugr configures Hermes, edit `lib/agents/hermes-local.sh`.
To change the kit's network rules, edit `spec.yaml`. From the Draugr
checkout, run the first command to validate the kit. Save your work.
Run the second command from the project directory to recreate the mound.

```bash
sbx kit validate share/hermes-local
dr-up --recreate
```

`dr-up` reports changes to the kit. It waits for you to request
a rebuild.

[Agent support](../../docs/AGENT-SUPPORT.md#hermes-agent-on-a-local-model)
[The model settings](../../docs/CONFIG.md#draugr_model)
[The query-only proxy](../ollama-proxy/)
