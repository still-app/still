# Still Story Translation

An optional API 1.7 text processor. Install its four-file package and configure
**Settings → Story translation**. It is disabled by default. Choose a compatible
model service, check its model list, choose a model, then enable automatic
translation. The selected photograph's existing story updates in the dock;
original text remains available through the original/translation switch.
Missing stories are left empty. The plugin does not invent a background story,
change source attribution, or upload image files.

## Model services

- **This computer:** connect an already running OpenAI-compatible HTTP(S)
  service on a loopback address (`127.0.0.1`, `::1`, or `localhost`). Examples
  include LM Studio, llama.cpp server and Ollama's OpenAI compatibility endpoint.
  Still does not install a model or inference runtime. It does not call a LAN or
  cloud endpoint under this label, use an HTTP proxy, or fall back to the cloud.
  This identifies the service connection, not what that service does internally:
  select a locally installed model, since a local server can itself proxy a cloud
  model. Still does not control a separately managed server's routing.
- **API:** explicitly select a LAN or remote OpenAI-compatible service. Remote
  services require HTTPS; a private LAN IP can deliberately use HTTP. An
  optional API key is stored in private plugin credentials, sent as a Bearer
  header, and omitted from inspection and text caches. Story text is sent only
  after the plugin has been configured and enabled.

The base URL should include the API prefix, for example
`http://127.0.0.1:1234/v1`. The connection check calls `GET models` and does not
send a story. Translation uses `POST chat/completions`, non-streaming text
messages, temperature zero and an 8192-token ceiling. Only a complete, nonempty
plain text response is accepted; truncated/refused responses retain the source.
A model-list check proves connectivity, not a model's translation quality.
There is no mandatory model download, account, or paid service.

## Plugin and task boundaries

The no-WASI module declares `text_processor`, the `translate` operation and the
`openai_chat` transport. It creates bounded system/user messages from the source
text and language tags. The same public SDK works for community text processors.
The host owns the explicit connection, credentials, response limits and task
lifetime; the module receives neither files nor secrets. It cannot choose a
second endpoint or run a native executable.

Selection changes are debounced, old requests are cancelled, and late responses
cannot replace a newer selection. Cancelling closes the HTTP request rather
than calling a shared server's global interrupt endpoint; a remote service may
finish computation on its side. Disabling or entering data maintenance cancels
and drains owned tasks. No model or GPU worker remains in Still when disabled.

Original text is retained verbatim. Derived translations are disposable JSON
under `cache/thumbnails/story-translations`, keyed by source content, source and
target language, verified Wasm SHA-256, plugin version, generated plan,
connection settings and credential revision. Changing language/configuration or
replacing the module cannot reuse a different translation. Cache files contain
no key; clearing the cache causes the next selected story to be translated again.
Inputs are bounded to 32 KiB and translated output to 96 KiB.

## Verification

Permanent tests use a loopback HTTP fixture with the real Wasm package and native
bridge to verify payloads, credential placement, caching, original retention,
configuration changes, cancellation and disabling. Such fixture output is test
text, not evidence of real model translation quality. No cloud credentials or
local model are bundled. Real model quality and remote-provider compatibility
must be evaluated with the user's chosen service.

Protocol references: [LM Studio OpenAI compatibility](https://lmstudio.ai/docs/developer/openai-compat),
[llama.cpp server](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md),
[Ollama OpenAI compatibility](https://docs.ollama.com/api/openai-compatibility).
