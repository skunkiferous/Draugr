# Query-only access to Ollama

`ollama-proxy` runs nginx in front of a local Ollama server. You can use
it by itself or let a mound reach it through `DRAUGR_WSL_REACH`.
[Draugr configuration](../../docs/CONFIG.md)

## Why use the proxy

Ollama has **no authentication and no read-only mode**. Each client that can reach port 11434 can
also do these things:

| | |
|---|---|
| `POST /api/pull`, `/api/push` | get and publish models over your network |
| `POST /api/create` | build a model, and read local files while it does that |
| `POST /api/copy`, `DELETE /api/delete` | change and destroy what you installed |
| `POST /api/blobs/<digest>` | upload of any blob |

nginx lets clients send queries while blocking management paths.

## The layout

```
Ollama        127.0.0.1:11434    loopback only. Nothing off the host can reach it
this proxy    0.0.0.0:11435      the only way in, query-only
your sandbox  DRAUGR_WSL_REACH="11435"
```

Bind Ollama to loopback so only the local machine can call its management
API. If you set `OLLAMA_HOST=0.0.0.0` for direct access from a mound, remove it
before using the proxy.

The proxy listens on all WSL interfaces by default. With default NAT,
the Windows host and its distros can reach it. With
`networkingMode=mirrored` in `%USERPROFILE%\.wslconfig` or a
`netsh interface portproxy` rule, the LAN can reach it too. Run
`dr-doctor` to see the network setup. You can set
`OLLAMA_PROXY_LISTEN` to a specific interface. A WSL IP on a mirrored
network is also an address on the Windows host.

## Use

```bash
sudo apt install nginx          # see the warning below
./ollama-proxy start            # starts, and waits until it really answers
./ollama-proxy status           # is the proxy up, is Ollama up behind it
./ollama-proxy stop
./ollama-proxy config           # print the rendered config, and validate it
```

Run the script from its directory. `install.sh` links the commands in
`bin/`. You can add your own link for this optional tool.

```bash
ln -s "$PWD/ollama-proxy" ~/.local/bin/ollama-proxy
```

Environment variables can override each value: `OLLAMA_PROXY_LISTEN` (default `0.0.0.0`),
`OLLAMA_PROXY_PORT` (`11435`), `OLLAMA_PROXY_UPSTREAM` (`127.0.0.1:11434`), `OLLAMA_PROXY_STATE`
(`$XDG_STATE_HOME/ollama-proxy`), `OLLAMA_PROXY_TEMPLATE`.

> On a systemd machine, `apt install nginx` starts the system nginx on
> port 80. The proxy uses its own instance. Run
> `sudo systemctl disable --now nginx` if you want to stop the system instance.

### Start it automatically

To start the proxy when you run `dr-up`, add a trusted `post-up` hook.

```bash
# .draugr/hooks/post-up
#!/usr/bin/env bash
~/path/to/ollama-proxy start
```

`start` is safe to run again. It waits for the listener before returning.

## How nginx instances stay separate

The proxy runs as a normal user and uses its own prefix, configuration,
PID file, logs, and temporary files. It leaves `/etc/nginx` alone. Tests
on nginx 1.28.3 showed that both instances could serve at the same time,
and that stopping the proxy left the system instance running.

## What is allowed

A full test against a real Ollama gave:

```
GET  /healthz                200      nginx itself, no upstream: the readiness probe
GET  /api/version            200      POST /api/pull                 403
GET  /api/tags               200      POST /api/create               403
POST /api/chat               200      POST /api/push                 403
POST /v1/chat/completions    200      POST /api/copy                 403
GET  /v1/models              200      DELETE /api/delete             403
POST /v1/messages            200      POST /api/blobs/sha256:abc     403
GET  /api/chat               403      GET  /api/anything-new-later   403
POST /api/tags               403
```

The proxy checks methods on the listed `/api/` paths. It blocks other
`/api/` paths, even when a new Ollama version adds them.

It forwards the whole `/v1/` prefix. In Ollama 0.32.14, that included
the OpenAI model, completion, and embedding endpoints. `/v1/files`
returned 404. If your clients only use `/v1/`, you can remove the
`/api/` locations.

Ollama has served the Anthropic Messages API at `/v1/messages` since
0.14. A test with nginx 1.24.0 and Ollama 0.32.14 returned 200 for
`POST /v1/messages` through the proxy. Use `ANTHROPIC_BASE_URL` to send
Claude Code requests there. Check which endpoints a new Ollama release
adds under `/v1/` before you use it.

In a test on 0.32.14, `/api/chat` returned
`{"error":"model '...' not found"}` for an uninstalled model without
downloading it.

## The Host header

Ollama checks the `Host` header to protect against DNS rebinding.
It can return 403 if the header does not name a local address. nginx
would send the upstream name, `ollama`, by default. The proxy sets the
header to the upstream address. The failure appeared in a test after
Ollama moved from `0.0.0.0` to loopback.

## Limits of query access

- **Resource exhaustion.** Each allowed request is legitimate. An application can keep the GPU busy or load
  a large model repeatedly. nginx can limit request rates.
- **Which model.** Filtering by model needs access to the request body. Use njs,
  Lua, or a proxy that can read the JSON.
- **Prompt content as a channel.** The application can put all that it can read into a prompt. That
  is part of each inference access.

You can also give Ollama's system user read-only access to its model
directory. Then the filesystem blocks changes even if the request reaches
Ollama. Restore write access when you need to install a model.
