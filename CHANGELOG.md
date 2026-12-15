# Changelog

## 0.1.0

First release. Needs Zig 0.16.

- Questions as Zig types: `jev.Yes`, `jev.Choice(E)`, `jev.Score`, with instructions and
  criteria in `jev_meta`. The request JSON is built at compile time; mistakes in a rubric
  are compile errors that name the field.
- `jev.Client`: `ask`, `askResponse` (answers with model id and token usage) and `askRaw`
  (questions and answers as `std.json.Value`).
- Configuration from options or `TYPESAFE_API_KEY`, `TYPESAFE_BASE_URL`,
  `TYPESAFE_DEFAULT_MODEL`.
- Retries with backoff and jitter on 408, 429, 5xx, connection errors and timeouts;
  `retry-after-ms` and `Retry-After` are honoured; 30 s budget per call. Per-attempt
  timeout. All waiting goes through the `std.Io` given to the client.
- Errors as a precise Zig error set, with status, server message and request id in
  `client.last_error`.

Known limits:

- Proxy environment variables are ignored (see README).
- Images and `box` questions are only reachable through `askRaw` and have not been run
  against the API.
- Tested on Linux only so far.
