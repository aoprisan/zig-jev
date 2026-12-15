# Jev wire format (M0)

What `jev.zig` has to send and parse, checked against TypeSafe's own material.
Read on 2026-12-15.

## Sources

| Tag | Source | Notes |
|-----|--------|-------|
| **[api]** | `https://api.typesafe.ai/openapi.json` (OpenAPI 3.1, API version 0.2.0) | Authoritative for shapes. Examples below marked [api] are copied from it. |
| **[docs]** | `https://docs.typesafe.ai` (`api/system-one`, `api/errors`, `models`, `primitives/*`, `images`, `sdk/python/usage/basic`) | Limits, status codes, gateways. |
| **[py]** | Official Python SDK `typesafe-sdk` 0.7.6 (PyPI) | Client behaviour: headers, retries, error message extraction. |
| **[rs]** / **[scala]** | `aoprisan/typesafe-ai-rust-sdk`, `aoprisan/typesafe-ai-scala-sdk` (both 0.6.0, mirror `typesafe-sdk` 0.7.1) | Agree with [py] on everything below unless a difference is noted. |

Checked live on 2026-12-15 (M2): `GET /v1/models`, `POST /v1/systemone` with noul, choice
and score questions, the 400 for an unknown model and the `x-typesafe-request-id` header.
The other error statuses, images and box questions have not been sent to the live API. Items that rest on SDK code only, with no statement in [api] or [docs], are
marked *(SDK only)*.

## 1. Endpoints and auth

| | |
|---|---|
| Base URL | `https://api.typesafe.ai` (trailing `/` on a configured base URL is stripped) |
| Ask | `POST {base_url}/v1/systemone` |
| List models | `GET {base_url}/v1/models` |
| Auth | `Authorization: Bearer <key>` |
| Request body | `Content-Type: application/json`, UTF-8, no BOM |
| Response body | `application/json` |

## 2. Request

```
{
  "model":     string,                      // required
  "state":     string | object | array,     // required
  "questions": { "<name>": Question, ... }, // required, at least one
  "assets":    { "<ref>": Asset, ... }      // optional, images only, see §8
}
```

- `model`, `state` and `questions` are all required by the API [api]. The SDKs fill
  `model` from config, default `jev-latest`.
- The question name is chosen by the caller, is never shown to the model, and is the
  key of the answer in the response [docs].
- All questions see the same `state` and are answered independently [docs].
- Key order of `questions` is preserved on the wire by all SDKs; the API does not
  document that order matters.

### Question kinds

`type` is the discriminator. There are four values: `noul`, `choice`, `score`, `box`.
There is no `boolean` type anywhere in [api], [docs] or the SDKs; yes/no is `noul`.

| `type` | `instructions` | `criteria` |
|--------|----------------|------------|
| `noul` | optional | optional object `{"true": ..., "false": ...}`, either key optional |
| `choice` | optional | **required** object: option name -> description or `null`, at least 1, at most 255 options |
| `score` | optional | **required** array of level descriptions, lowest first, 1 to 10 entries (docs: "should have at least two") |
| `box` | optional | none (Jev 1.14 only, needs the images header, see §8) |

- `instructions`, every `criteria` value and every score level may be a string, a
  JSON object, an array, or `null` ("advanced structure") [api][docs].
- A `choice` option with `null` is "interpreted by its name alone" [api].
- A score level's number is its index in `criteria`, starting at 0 [docs].
- A `noul` needs `instructions` or at least one described outcome. This is enforced
  client-side by [py] 0.7.6; [api] marks both optional. *(SDK only)*
- Fields left unset are omitted, not sent as `null` [py][rs][scala].

### Request examples [api]

Noul:

```json
{
  "model": "jev-latest",
  "state": "I was charged twice for my subscription this month. Please refund the extra charge.",
  "questions": {
    "billing": { "type": "noul", "instructions": "Is this message about billing?" }
  }
}
```

Noul with criteria (schema example values from [api]):

```json
{
  "type": "noul",
  "instructions": "Is this message spam?",
  "criteria": { "true": "Unsolicited advertising", "false": "A legitimate conversation" }
}
```

Choice:

```json
{
  "model": "jev-latest",
  "state": "I was charged twice for my subscription this month. Please refund the extra charge.",
  "questions": {
    "tone": {
      "type": "choice",
      "instructions": "What is the tone of this message?",
      "criteria": {
        "angry": "An upset or hostile message",
        "calm": "A neutral or polite message",
        "excited": "An enthusiastic or eager message"
      }
    }
  }
}
```

Choice with undescribed options (from the Python SDK readme):
`"criteria": {"billing": null, "technical": null, "other": null}`.

Score:

```json
{
  "model": "jev-latest",
  "state": "I was charged twice for my subscription this month. Please refund the extra charge.",
  "questions": {
    "urgency": {
      "type": "score",
      "instructions": "How urgent is this message?",
      "criteria": ["Can wait", "Needs attention this week", "Needs attention today"]
    }
  }
}
```

`state` as an object (schema example from [api]):
`{"message": "Please help.", "subject": "Duplicate charge"}`.

## 3. Response (200)

```
{
  "model":   string,                     // the versioned id that answered, e.g. "jev-1.14.0"
  "answers": { "<name>": Answer, ... },  // same names as the request
  "usage":   { "input_tokens": int, "output_tokens": int }
}
```

All three are required in [api]. The SDKs tolerate a missing or empty `usage`.

| `type` | Fields (all required) |
|--------|----------------------|
| `noul` | `noul`: number 0..1, probability of yes |
| `choice` | `choice`: string, the most probable option. `confidence`: 0..1. `probabilities`: object option name -> 0..1, sums to about 1 |
| `score` | `score`: number, probability-weighted average level, may fall between levels. `confidence`: 0..1. `legend`: object `"0"`, `"1"`, ... -> the level description sent. `probabilities`: object with the same string keys -> 0..1 |
| `box` | `box`: `{top, bottom, left, right}` each 0..1. `confidence`: 0..1 **or `null`** |

- A `noul` answer has no `confidence` field; the number is both answer and certainty.
- `legend` and score `probabilities` are keyed by the level index **as a string**.
  `legend` values echo whatever was sent, so they may be objects or arrays.
- `confidence` is derived from the distribution; it is not `max(probabilities)`
  (the [api] choice example has `calm: 0.8` with `confidence: 0.7`).
- Unknown fields are ignored by every SDK. An answer with an unknown `type` is skipped
  with a warning rather than failing the response [py][rs][scala].
- A 2xx body that is not this shape is a "response validation" error in the SDKs,
  reported with a dotted path such as `answers.tone.confidence`.

### Response examples [api]

Noul:

```json
{
  "model": "jev-latest",
  "answers": { "billing": { "type": "noul", "noul": 0.98 } },
  "usage": { "input_tokens": 120, "output_tokens": 12 }
}
```

Choice:

```json
{
  "model": "jev-latest",
  "answers": {
    "tone": {
      "type": "choice",
      "choice": "calm",
      "confidence": 0.7,
      "probabilities": { "angry": 0.15, "calm": 0.8, "excited": 0.05 }
    }
  },
  "usage": { "input_tokens": 120, "output_tokens": 12 }
}
```

Score:

```json
{
  "model": "jev-latest",
  "answers": {
    "urgency": {
      "type": "score",
      "score": 1.7,
      "confidence": 0.55,
      "legend": { "0": "Can wait", "1": "Needs attention this week", "2": "Needs attention today" },
      "probabilities": { "0": 0.1, "1": 0.1, "2": 0.8 }
    }
  },
  "usage": { "input_tokens": 120, "output_tokens": 12 }
}
```

A real multi-answer response from [docs] (`primitives/noul`), showing the versioned
model id:

```json
{
  "model": "jev-1.14.0",
  "answers": {
    "is_human_escalation": { "type": "noul", "noul": 0.98 },
    "is_repeat_contact": { "type": "noul", "noul": 0.95 }
  },
  "usage": { "input_tokens": 344, "output_tokens": 43 }
}
```

## 4. Errors

### Status codes [docs]

| Status | Meaning | Retry |
|--------|---------|-------|
| 400 | Body breaks a request rule (§6), or `max_tokens_exceeded` (over the context length), or an image problem | no |
| 401 | Missing or invalid API key | no |
| 413 | Body over 32 MiB | no |
| 415 | Unsupported `Content-Encoding` | no |
| 422 | Body failed validation (missing field, malformed question) | no |
| 429 | Rate limit (tokens per second or requests per second, per organization) | yes |
| 529 | Overloaded | yes |

The SDKs also classify 403 and 404, and treat every 5xx as a server error.

### Error bodies

400 [api]: `detail` is a string or an object. Long text is shortened by the server and
ends with `…`.

```
{ "detail": string | object }
```

422 [api] (FastAPI style): `detail` is an array.

```json
{
  "detail": [
    { "loc": ["body", "state"], "msg": "Field required", "type": "missing" }
  ]
}
```

Each entry has `loc` (array of strings and integers), `msg`, `type`, and optionally
`input` and `ctx`. A longer `loc` from the schema examples:
`["body", "questions", "urgency", "score", "criteria"]`.

Other statuses: no body schema is published. The SDKs do not assume one and extract a
message in this order *(SDK only)*:

1. `error` if it is a string
2. `error.message`
3. `message`
4. `detail` if it is a string
5. `detail.message`
6. `detail` if it is an array: each entry becomes `"<loc without 'body', joined by '.'>: <msg>"`, joined by `"; "`
7. otherwise the raw body, cut to 200 characters plus `…`; an empty body is `status code (no body)`

A non-JSON body is kept as text (`529` with body `Overloaded` appears in [rs] and
[scala] tests). The [scala] test fixtures use `{"detail": "Invalid API key"}` for
401 and `{"detail": "slow down"}` for 429; these are fixtures, not captured responses.

## 5. Headers

Sent by the official SDK on every request [py]:

| Header | Value |
|--------|-------|
| `Authorization` | `Bearer <key>` |
| `Accept` | `application/json` |
| `Content-Type` | `application/json` (when there is a body) |
| `User-Agent` | `typesafe-sdk/<version>` |
| `X-TypeSafe-SDK` | `typesafe-sdk/<version>` |
| `X-TypeSafe-Runtime` | e.g. `python/3.13.1 (linux; x86_64)` |
| `X-TypeSafe-Retry-Count` | attempt number, only on retries (1 for the first retry) |

Only `Authorization` and `Content-Type` are needed according to the curl examples in
[docs]. Caller-supplied headers cannot override the ones above in any SDK.

Opt-in request headers [api]:

| Header | Value | Effect |
|--------|-------|--------|
| `TypeSafe-Danger-Zone-Long-Context` | `true` | Raises both context limits to 262k tokens |
| `TypeSafe-Danger-Zone-Images` | `true` | Required for `assets` or `box` questions; without it the API returns 400 |

Response headers:

| Header | Meaning |
|--------|---------|
| `x-typesafe-request-id` | Request id. Used by all SDKs; shown in [docs] only as `result.request_id`. |
| `retry-after` | Seconds, or an HTTP date. Named in [docs] for 429. |
| `retry-after-ms` | Milliseconds; SDKs check it before `retry-after`. *(SDK only)* |

No `x-ratelimit-*` style headers are documented or read by any SDK.

Optional request compression [docs]: `Content-Encoding: gzip` or `zstd`, one layer. The
Python SDK compresses bodies of 1024 bytes or more with zstd when it can. Not needed.

## 6. Limits

| Limit | Value | Source |
|-------|-------|--------|
| Per-request context (`state` plus all questions) | 64k tokens | [docs] |
| Per-question context (`state` plus one question) | 32k tokens | [docs] |
| Both, with the long-context header | 262k tokens | [docs] |
| Number of questions | no separate limit | [docs] |
| Choice options | at most 255 | [docs] |
| Score levels | 1 to 10 | [api] min, [docs] max |
| Body size | 32 MiB (413 above it) | [docs] |
| Nesting | 64 levels in each of `state`, `instructions`, `criteria` | [docs] |
| Numbers | finite only; no `NaN`, `Infinity`, or overflow like `1e400` | [docs] |

Pricing is per input token; output tokens are free [docs].

## 7. Models

`GET /v1/models` response [api]:

```json
{
  "models": [
    { "name": "jev-latest", "description": "The latest iteration of TypeSafe's System One Model: Jev", "release_date": "2026-10-22T02:00:00+00:00" }
  ]
}
```

All three fields of an entry are required strings. The live API returns `release_date` as
a full timestamp with offset (seen 2026-12-15), although the OpenAPI example shows a date.
The endpoint currently lists aliases only; versioned ids are accepted whether listed
or not [docs].

| Name | Kind | Points to (2026-12-15) |
|------|------|------------------------|
| `jev-latest` | alias, SDK default | `jev-1.14.0` |
| `jev-preview` | alias | `jev-1.14.0` |
| `jev-1.14.0` | versioned | text, images, noul/choice/score/box |
| `jev-1.13.0` | versioned | text, images, noul/choice/score |

## 8. Images and box questions (out of scope for v0.1)

Recorded so the request/response types leave room for them.

- An image goes in `assets` under a reference string. Wherever that string appears in
  `state`, `instructions` or `criteria` the model sees the image. Every asset must be
  referenced.
- JSON form: `{"type": "image", "format": "png" | "jpg" | "jpeg", "data_base64": "..."}`.
- Multipart form (recommended by [docs], used by [py] 0.7.6): the JSON request is the
  first part, named `request`; each image is its own part and the asset is
  `{"type": "image", "part": "<part name>"}`. [rs] and [scala] send base64 only.
- PNG or JPEG, 280 to 1568 pixels a side, 16 MiB per file.
- Box answer example [api]:
  `{"type": "box", "box": {"top": 0.2, "bottom": 0.66, "left": 0.19, "right": 0.68}, "confidence": null}`.

## 9. Gateways

The same body goes to `{base_url}/v1/systemone`; only the base URL, key and model id
change [docs]:

| Gateway | `base_url` | `model` |
|---------|-----------|---------|
| OpenRouter | `https://openrouter.ai/api` | `~typesafe/jev-latest` |
| Vercel AI Gateway | `https://ai-gateway.vercel.sh/typesafe` | `typesafe-ai/jev` |
| Pydantic AI Gateway | `https://gateway-us.pydantic.dev/proxy/typesafe` | `jev-latest` |

Runware and Cloudflare AI Gateway are not mentioned in [docs]. [rs] and [scala] test a
Cloudflare-style setup: a base URL with its own path prefix plus an extra
`cf-aig-authorization` header, which only needs `base_url` and `extra_headers`.

## 10. Reference client behaviour

Defaults shared by [py], [rs] and [scala]. None of this is required by the API.

| Setting | Value |
|---------|-------|
| Timeout | 10 s per attempt |
| Retries | 2 after the first attempt |
| Retried | 408, 429, every 5xx (so 529), connection errors, timeouts |
| Never retried | 400, 401, 403, 404, 413, 415, 422 |
| Backoff | `min(max, initial * 2^(attempt-1))`, initial 0.5 s, max 5 s |
| Jitter | subtractive: `delay * (1 - rand * 0.25)` |
| Server hint | `retry-after-ms`, then `retry-after`, replaces the backoff delay |
| Budget | 30 s total per call; stop before a wait that would reach it |
| API key check | trimmed; must be non-empty printable ASCII without spaces |
| Env values | trimmed; blank counts as unset |

Local validation before sending: at least one question; `choice` and `score` need
non-empty `criteria`.

## 11. What this changes in `docs/DESIGN.md`

For discussion before M1; nothing in DESIGN.md has been edited.

1. **`Score` needs levels.** `criteria` is a required, ordered array, so a `jev.Score`
   field with only a description cannot be sent. The levels must come from the type or
   from `jev_meta`, and a `Score` field without them has to be a compile error.
2. **Answer shapes are richer than the draft types.**
   - `Yes`: `probability` maps to `noul`. Fine as is.
   - `Choice(E)`: `probabilities` is always present (not optional), and there is a
     `confidence`.
   - `Score`: `value` maps to `score`, plus `confidence` and per-level `probabilities`.
     The value is on the scale `0 .. levels-1`, not `0 .. 1`.
3. **`description` vs `instructions`/`criteria`.** The wire has `instructions` on every
   kind and `criteria` with a different shape per kind (`{true,false}`, option map,
   level array). `jev_meta` should use those names and shapes.
4. **Noul without text.** A `Yes` field with no `jev_meta` entry would send
   `{"type": "noul"}`; the official SDK rejects that. Either require instructions or
   fall back to the field name.
5. **No `boolean` kind.** Section 1 of DESIGN.md mentions `boolean` "in some gateways";
   no source shows it. Gateways take the same body.
6. **Context is 64k per request / 32k per question**, not 32K.
7. **Retry defaults differ.** DESIGN.md: 3 retries, base 250 ms, cap 8 s, full jitter,
   statuses 429/500/502/503/504. Reference SDKs: 2 retries, 0.5 s to 5 s, 25%
   subtractive jitter, 408/429/all 5xx (529 is the documented overload status and is
   not in DESIGN.md's list), 30 s budget, `retry-after-ms`.
8. **README gateway list.** OpenRouter and Vercel are documented; Runware and
   Cloudflare are not.
9. **Useful extras to expose:** response `model` (versioned id), `usage`, and the
   `x-typesafe-request-id` header, for logging and error reports.
