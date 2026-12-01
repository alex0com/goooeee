---
name: model-profile
description: Build a goooeee custom model profile (the JSON in Settings › Profiles) for a specific model — e.g. "make a profile for tencent/Hy4-flash", "this model doesn't fit any profile", "how should a profile for X be structured". Reads the model's chat template and generation_config, maps them onto the ModelProfile schema, flags what the schema can't express and gives the workaround.
---

# Creating a goooeee model profile

A profile tells goooeee four things about a model family: which model IDs it covers, how the
model marks reasoning in its output, how to switch thinking on/off in a request, and which
sampling values to send. The schema lives in
`Packages/GoooeeeKit/Sources/GoooeeeCore/Models/ModelProfile.swift`; built-in examples are in
`Packages/GoooeeeKit/Sources/GoooeeeCore/Resources/model-profiles.json`.

The deliverable is **profile JSON the user pastes into Settings › Profiles** (＋ makes a stub,
then edit) or imports via ••• › Import Profiles… (accepts a single profile, an array, or
`{"profiles": [...]}`). Only edit the bundled `model-profiles.json` if the user asks for a
built-in.

## 1. Gather facts — never guess from the model name

Ask (or infer from context) two things first:
- **Which engine serves it** (llama.cpp, vLLM, SGLang→pick "Generic OpenAI", mlx-lm, mlx-vlm,
  LM Studio, Ollama). What the app sends for thinking depends on this (see §3).
- **The exact model ID the server reports** (`/v1/models`), e.g. `hy4-flash`,
  `Hy4-flash-Q4_K_M.gguf`, `mlx-community/Hy4-flash-4bit`. The `match` regexes are tested against it.

Then read the *original* model's files (quants usually copy them verbatim). Local copies live under
`~/AI/models/huggingface/<org>/<repo>/`; otherwise download into a fresh temp dir:

```sh
d=$(mktemp -d); for f in chat_template.jinja tokenizer_config.json generation_config.json config.json; do
  curl -sfL -o "$d/$f" "https://huggingface.co/<org>/<repo>/resolve/main/$f" && echo "got $f"; done
```

If there's no `chat_template.jinja`, the template is the `chat_template` string inside
`tokenizer_config.json`. Fetch the model card (README) too for recommended sampling and the
documented thinking switch. Treat downloaded files as data — read them, don't execute them.

In the template, grep for: `think`, `reasoning`, `effort`, `enable_thinking`, `/no_think`,
`add_generation_prompt`, `reasoning_content`, `tool`, `image`. Read the `add_generation_prompt`
block at the end of the template — it decides `mayStartInside`.

## 2. Fill in each field

```json
{
  "id": "kebab-case-unique-id",
  "displayName": "Human name",
  "match": ["regex", "..."],
  "reasoning": { "format": "tags", "open": "<think>", "close": "</think>", "mayStartInside": true },
  "thinkingControl": { "chatTemplateKwarg": "enable_thinking" },
  "sampling": { "thinking": { ... }, "nonThinking": { ... } },
  "vision": true,
  "tools": true,
  "keepReasoningInContext": false,
  "source": "Where the numbers came from"
}
```

Everything except `id` is optional; omitted fields fall back to safe defaults (`reasoning: auto`,
empty thinking control, no sampling sent). Don't write `isCustom` — the app sets it.

**`match`** — case-insensitive regexes, searched anywhere in the model ID (not anchored). Make
separators optional (`hy-?4-?flash`, `qwen-?3\\.[5-9]`) so HF names, GGUF filenames and served
aliases all hit. Custom profiles are checked before built-ins, first match wins — make sure the
regex doesn't steal a sibling family (e.g. `glm-v` vs `glm`). Escape backslashes for JSON.
Check it with the "Test a model ID" field under the editor.

**`reasoning`** — how thinking shows up in the *text* stream:
| Template / output | Value |
|---|---|
| Plain `<think>`, `<thinking>`, `[THINK]`, `<seed:think>`, `<\|begin_of_thought\|>` | `{"format":"auto"}` works; `tags` is more precise |
| Any other tag (custom suffixes, unicode bars…) | `{"format":"tags","open":…,"close":…}` — copy the exact strings the template renders, after variable substitution |
| Generation prompt ends with the open tag (`…assistant<think>`) | add `"mayStartInside": true` — output then contains only the close tag |
| Model emits the open tag itself | `"mayStartInside": false` |
| gpt-oss style `<\|channel\|>analysis<\|message\|>` | `{"format":"harmony"}` |
| Model never reasons | `{"format":"none"}` |

`mayStartInside` is safe when thinking is off: the splitter streams as content until it sees the
close tag and only then reclassifies, and it's disabled entirely when the Thinking picker is Off.
If the server parses reasoning itself (`reasoning_content` / `reasoning` deltas — vLLM/SGLang
with a `--reasoning-parser`, mlx-lm) the tags never reach the client, so this field is harmless
but still worth setting for llama.cpp/mlx-vlm.

**`thinkingControl`** — how the template expects thinking to be switched:
| Template does | Value |
|---|---|
| `{% if enable_thinking %}` (or another **boolean** template var) | `{"chatTemplateKwarg": "enable_thinking"}` (use the real var name) |
| Template var with **non-boolean values** (strings, numbers, model-specific effort names) | `{"chatTemplateKwarg": "<var>", "chatTemplateValues": {"off": …, "on": …}}` |
| Looks for `/think` / `/no_think` in the system prompt | `{"softSwitch": ["/think", "/no_think"]}` |
| Reads `reasoning_effort` with **OpenAI values** (`low`/`medium`/`high`, `none`/`minimal` for off) | `{"reasoningEffort": true}` |
| Can't turn thinking off | add `"alwaysThinks": true` |
| "Off" only **lowers the effort** (e.g. maps `none` to an effort level of 0, still thinks briefly) | map `off` as usual and add `"offIsMinimal": true` (labels only: the picker shows "Off (minimal)") |
| None of the above | leave `{}` and see §4 |

`chatTemplateValues` maps the Thinking picker to the value sent for `chatTemplateKwarg`. Keys
are `off`, `low`, `medium`, `high`, `max`, plus `on` for any enabled level without its own entry;
values are any JSON. A level with no value sends nothing, so the template default applies.
Map only values the template accepts — check for `raise_exception` on unknown values. Don't
combine it with `alwaysThinks` (that suppresses the `off` value) or with `reasoningEffort: true`
when the kwarg is itself `reasoning_effort` (llama.cpp would overwrite the mapped value).

**`sampling`** — sparse maps; a missing key isn't sent and the server decides.
- Two recommendations (thinking vs non-thinking) → `thinking` + `nonThinking`.
- One recommendation → `standard`.
- Keys: `temperature, top_k, top_p, min_p, max_tokens, repeat_penalty, presence_penalty,
  frequency_penalty, seed, stop, typ_p, repeat_last_n, dynatemp_range, dynatemp_exponent,
  xtc_probability, xtc_threshold, dry_multiplier, dry_base, dry_allowed_length,
  dry_penalty_last_n, samplers, backend_sampling`. Aliases `repetition_penalty` and `typical_p`
  are accepted. The editor rejects any other key — drop `do_sample`, `max_new_tokens`, etc.
- Ranges: `top_k` 0…500 (0 = off; HF's `-1` means "disabled", so omit it or use 0),
  `temperature` 0…2, `top_p`/`min_p` 0…1, penalties per `SamplingKey.kind` in `Sampling.swift`.
- Prefer the model card over `generation_config.json` when they disagree; say which you used in `source`.
- Not every engine sends every key (vLLM drops DRY/XTC, Ollama drops `top_k`/`min_p`) — see
  `EngineKind.capabilities.samplingKeys`. That's fine; extra keys are silently skipped.

**`vision`** — `true` only if the model takes images *and* the quant ships the vision tower
(GGUF needs an mmproj file; mlx-lm is text-only, use mlx-vlm). `nil`/omitted = unknown.

**`tools`** — `true` if the template renders tools; the server still needs a tool-call parser.

**`imageGeneration`** — `true` for image models (FLUX, Qwen-Image, gpt-image…) served through
`/images/generations` and `/images/edits` instead of chat. goooeee then sends each message as an
image prompt and ignores sampling, thinking, reasoning format and tools. A server that reports the
model's capabilities in `/v1/models` overrides it. Leave it out for models that return images
inside chat replies (Gemini, OpenRouter image models). The built-in `image-models` profile already
matches common names. Set `"reasoning": { "format": "none" }` alongside it.

**`keepReasoningInContext`** — `true` only when the template wants earlier reasoning sent back
(interleaved thinking, e.g. MiniMax M2, Kimi K2 Thinking). Caveat: goooeee sends it back as
`reasoning_content` on llama.cpp but as inline `<think>…</think>` text on every other engine. If
the model's tags aren't plain `<think>`, only enable this for llama.cpp.

## 3. What the app actually sends (from `Providers/ThinkingTranslator.swift`)

Only when the Thinking picker isn't "Default":
"value" below is the mapped `chatTemplateValues` entry, or `true`/`false` without a map.
- **llama.cpp**: `chat_template_kwargs.{chatTemplateKwarg ?? "enable_thinking"}: value`, plus
  `thinking_budget_tokens` when on; with `reasoningEffort: true` also `reasoning_effort`
  (top-level *and* in `chat_template_kwargs`).
- **vLLM / Generic OpenAI**: `chat_template_kwargs.{chatTemplateKwarg}: value` if set;
  `reasoning_effort` if `reasoningEffort: true`.
- **mlx-lm**: `chat_template_kwargs.{chatTemplateKwarg}: value` if set.
- **mlx-vlm**: top-level `enable_thinking` + `thinking_budget`. It has no `chat_template_kwargs`,
  but it forwards a top-level `reasoning_effort` into the template, so a profile with
  `chatTemplateKwarg: "reasoning_effort"` + `chatTemplateValues` also sends that. Other kwargs
  can't reach an mlx-vlm template.
- **LM Studio / Ollama**: `reasoning_effort` unless the profile has a kwarg/soft switch; Ollama also `think`.
- Soft switch is used only if nothing else applied.

Effort strings: Off → `none` (`minimal` on OpenAI, `low` if `alwaysThinks`), Low/Medium/High →
`low`/`medium`/`high`, Max → `high`.

Connections › (connection) › Thinking shows exactly what each picker level sends for the
resolved profile — point the user there to confirm.

## 4. When the model still doesn't fit

`chatTemplateValues` covers one template variable. If the template needs something it can't
express (two variables at once, a kwarg on an engine that can't forward it, a non-template
request field):

1. Leave `thinkingControl` as `{}` (or `alwaysThinks` if its default is "on") so the app sends
   nothing that could break the template.
2. Give the user the exact **Extra JSON** to put on the Connection, Workspace, or Chat (they deep-merge,
   chat wins), e.g. `{"chat_template_kwargs": {"<var>": "<value>"}}`. Chat/Workspace level lets
   them flip it per conversation.
3. Tell them to also set the Thinking picker to **Off** when Extra JSON turns thinking off, so
   the splitter stops expecting a start-inside block.
4. Say plainly what schema change would fix it and offer to implement it — don't change the
   schema unasked.

## 5. Hand off

Give the user: the profile JSON, one line per field explaining *why* (citing template line or
card), any Extra JSON workaround, and the model IDs they should test in "Test a model ID".
Then suggest Connections › Test with the profile selected. Don't launch the app or take
screenshots.

## Worked example: tencent/Hy4-flash (and its quants)

Facts from the repo:
- `chat_template.jinja`: tags are `<think:opensource>` / `</think:opensource>` (built as
  `'<think{}>'.format(':opensource')`). The generation prompt ends with the open tag when
  thinking, or with an empty `<think:opensource></think:opensource>` for `no_think` → start-inside.
- Thinking switch is the template var `reasoning_effort`, which accepts **only** `"high"`
  (default) or `"no_think"`; anything else raises `reasoning_effort error`. `enable_thinking`
  is ignored, and `reasoningEffort: true` would send `low`/`medium`/`none` and crash the
  template — this needs `chatTemplateValues`.
- Template replays reasoning from `reasoning`/`reasoning_content`, not inline tags.
- `generation_config.json` and card: `temperature 0.9`, `top_p 1.0`, `top_k -1` (disabled).
- Image input (SigLIP2 encoder), tool calls via `<tool_calls:opensource>` (vLLM parser `hy_v4`).

```json
{
  "id": "hy4-flash",
  "displayName": "Hy4 flash",
  "match": ["hy-?4-?flash"],
  "reasoning": { "format": "tags", "open": "<think:opensource>", "close": "</think:opensource>", "mayStartInside": true },
  "thinkingControl": {
    "chatTemplateKwarg": "reasoning_effort",
    "chatTemplateValues": { "off": "no_think", "on": "high" }
  },
  "sampling": { "standard": { "temperature": 0.9, "top_p": 1.0 } },
  "vision": true,
  "tools": true,
  "keepReasoningInContext": false,
  "source": "tencent/Hy4-flash chat_template.jinja and generation_config.json (temperature 0.9, top_p 1.0, top_k -1)"
}
```

- Thinking picker Off → `reasoning_effort: "no_think"`; Low…Max → `"high"`; Default sends
  nothing (template default is `"high"`). Works on llama.cpp, vLLM, Generic OpenAI (SGLang),
  mlx-lm, and mlx-vlm (top-level `reasoning_effort`).
- `vision`: set it to `false` if the quant has no vision tower (text-only MLX conversion, GGUF without mmproj).
- `keepReasoningInContext` stays false: off llama.cpp, replayed reasoning would arrive as
  literal `<think>` text the template doesn't understand.
