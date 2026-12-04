---
name: alpha2-api
description: Call the Alpha2 (alpha2.multilingualai.com) v3 API to machine-translate text and generate text-to-speech audio for low-resource languages, and to draft Bible books in the /bible area. Use when you need to translate a batch of lines between languages, synthesize speech from text, list the languages, engines and voices a user can use, manage a saved glossary, or drive any Alpha2 /api/v3 endpoint. Covers auth, submit → poll (or SSE), result shapes, errors and limits.
---

# Alpha2 API (v3)

Alpha2 translates and speaks text in low-resource languages. In v3 everything runs as a **job**: you submit lines, get a job back at once, and poll it (or stream its events) until it finishes. TTS runs speak a job's lines, either new text or a finished translation's output.

## Invocation

This skill is user-invocable. Users can say:
- `/alpha2-api`: show usage help
- `/alpha2-api translate <src_iso> <trg_iso> <text>`: translate text and poll to completion
- `/alpha2-api tts <language_iso> <text>`: synthesize speech and return audio URLs
- `/alpha2-api engines <src_iso> <trg_iso>`: list the engines you can use for a language pair
- `/alpha2-api voices <language_iso>`: list TTS voices and speakers for a language

## API details

- **Base URL**: `https://alpha2.multilingualai.com/api/v3` (production)
- **Swagger UI**: https://alpha2.multilingualai.com/api/docs
- **OpenAPI spec**: https://alpha2.multilingualai.com/api/openapi.json (authoritative for every parameter and schema)

**Gotcha**: FastAPI is mounted under Django at `/api`, so every path is `/api/v3/...`. Without the `/api` prefix you get Django 404s.

Language codes are ISO 639-3 (`eng`, `swh`, `fra`).

`/api/v2` (text collections) still works, now on the same job system, but it is the legacy shape: use v3 for new work.

## Credentials

Send your API key in either header:

```bash
-H "api_key: ${ALPHA2_API_KEY}"
# or
-H "Authorization: Bearer ${ALPHA2_API_KEY}"
```

Get or regenerate the key in the web app while signed in (the endpoints behind that page, `/api/v3/api-key`, accept only a signed-in session, not a key). Usage is billed to the key's owner. Ask the user for their key if `ALPHA2_API_KEY` isn't set, and never commit it.

```bash
export ALPHA2_API_KEY="your_api_key_here"
A2=https://alpha2.multilingualai.com/api/v3

# Sanity check: 401 without a valid key, 200 with one
curl -s -o /dev/null -w "%{http_code}\n" "$A2/credit" -H "api_key: ${ALPHA2_API_KEY}"
```

## Endpoints

Paths are relative to `$A2`.

| Endpoint | What it does |
|---|---|
| `GET  /languages` | Languages you can translate between: each has `iso`, `name`, `rtl`, `groups`, `from_groups`, `to_groups`; plus listed `pairs` |
| `GET  /engines?source=<iso>&target=<iso>` | Engines for the pair, default first: `slug`, `name`, `rate_per_word`, `supports_glossary`, `default`, `remembered` |
| `POST /translations` | Submit a translation job (201) |
| `GET  /translations/{id}` | The job with its `lines` and `progress` |
| `GET  /translations/{id}/events` | Server-sent events as lines land |
| `GET  /translations?limit=&offset=&kind=&q=` | Your jobs, newest first (`results`, `next_offset`) |
| `DELETE /translations/{id}` | Hide a job from the list; `POST /translations/{id}/restore` undoes it |
| `POST /translations/{id}/purge` | Delete a finished job's text for good (billing record kept) |
| `GET  /credit` | What's left this month (`mode`: `credit`, `cap` or `exempt`) |
| `GET  /rates` | Price list: engine rates per word, voice rates per minute, volume discount, monthly credits |
| `GET/POST /glossary`, `DELETE /glossary/{entry_id}`, `POST /glossary/import`, `GET /glossary/export` | Your saved glossary for a pair |
| `GET  /tts/languages` | Languages with an active voice |
| `GET  /tts/voices?language=<iso>` | Voices (`model_id`, `name`, `rate_per_minute`, `speakers[]`) |
| `POST /tts` | Start a TTS run (201) |
| `GET  /tts/{run_id}?offset=&limit=` | The run with its `audios` (paged, up to 500) |
| `GET  /tts/{run_id}/download` | Every finished line's WAV in one zip |
| `GET  /tts` | Your runs, newest first |

Not for API keys: documents (`/documents/...`), retrying failed lines (`/translations/{id}/retry`) and `/warm` answer 403 to a key; they belong to the web pages. To retry failed lines with a key, submit them as a new translation.

## Translate

1. (Optional) Pick an engine. Leave `engine` out and Alpha2 picks the default for the pair:

```bash
curl -s "$A2/engines?source=eng&target=swh" -H "api_key: ${ALPHA2_API_KEY}"
```

2. Submit. Send exactly one of `text` (split on newlines; blank lines at the ends are dropped) or `lines` (a JSON array). Optional: `engine` (a slug), `glossary` (`{"source term": "target term"}`, for engines with `supports_glossary`), `use_saved_glossary` (default `true`).

```bash
JOB_ID=$(curl -s -X POST "$A2/translations" \
  -H "api_key: ${ALPHA2_API_KEY}" -H "Content-Type: application/json" \
  -d '{"source_language": "eng", "target_language": "swh", "lines": ["Hello, world.", "How are you?"]}' \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])")
```

3. Poll the job every 3-5 s until `final` is true (job `status` `done` or `failed`):

```bash
curl -s "$A2/translations/${JOB_ID}" -H "api_key: ${ALPHA2_API_KEY}"
```

The job looks like this (abridged):

```json
{
  "id": 123, "kind": "api", "status": "running",
  "source_language": "eng", "target_language": "swh",
  "engine": {"slug": "...", "name": "..."},
  "source_words": 5, "billed_words": 5, "rate_per_word": 0.001, "cost": 0.005, "final": false,
  "progress": {"pending": 1, "done": 1, "failed": 0, "total": 2},
  "glossary": null, "error": "",
  "lines": [
    {"line_no": 1, "source": "Hello, world.", "output": "Habari, dunia.", "status": "done", "error": ""},
    {"line_no": 2, "source": "How are you?", "output": null, "status": "pending", "error": ""}
  ]
}
```

Job `status`: `queued`, `running`, `done`, `failed`. Line `status`: `pending`, `done`, `failed`. Money fields are estimates while the job runs and final once `final` is true. Identical lines are translated and billed once.

**Streaming instead of polling**: `GET /translations/{id}/events` is `text/event-stream`. It sends `lines` events (the first is a snapshot of every line landed so far), `: ping` comments every 15 s, then one `job` event with the finished summary, and closes. Reconnect to resume: the snapshot covers what you missed.

```bash
curl -sN "$A2/translations/${JOB_ID}/events" -H "api_key: ${ALPHA2_API_KEY}"
```

## Text to speech

1. Find a voice (optional; leave `model_id` out for the language's default):

```bash
curl -s "$A2/tts/voices?language=swh" -H "api_key: ${ALPHA2_API_KEY}"
```

2. Start a run. Send either `text` + `language`, or `job_id` (a finished translation of yours: it speaks the output). Optional `model_id` and `speaker_id` (from `speakers[].id`).

```bash
RUN_ID=$(curl -s -X POST "$A2/tts" \
  -H "api_key: ${ALPHA2_API_KEY}" -H "Content-Type: application/json" \
  -d '{"language": "swh", "text": "Habari, dunia.\nHabari yako?"}' \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])")
```

3. Poll until `status` is `done` (or `failed`, meaning every line failed):

```bash
curl -s "$A2/tts/${RUN_ID}" -H "api_key: ${ALPHA2_API_KEY}"
```

The run has `status` (`running`, `done`, `failed`), `progress` (`total`, `complete`, `failed`, `pending`), `failure` (null, or `no_voice`, `script` or `service` when lines failed) and `audios[]`: `line_no`, `text`, `status`, `audio_url` (a pre-signed S3 URL valid for about an hour, set once the line is complete) and `duration`. Page with `offset`/`limit` and follow `next_offset`. Download each `audio_url` promptly, or fetch everything at once:

```bash
curl -s -o "speech-${RUN_ID}.zip" "$A2/tts/${RUN_ID}/download" -H "api_key: ${ALPHA2_API_KEY}"
```

## Saved glossary

Terms saved for a pair apply to every job on that pair whose engine takes a glossary (unless the job sends `use_saved_glossary: false`).

```bash
curl -s "$A2/glossary?source=eng&target=swh" -H "api_key: ${ALPHA2_API_KEY}"
curl -s -X POST "$A2/glossary" -H "api_key: ${ALPHA2_API_KEY}" -H "Content-Type: application/json" \
  -d '{"source_language": "eng", "target_language": "swh", "terms": {"grace": "neema"}}'
# Import two columns (term, translation), CSV or tab-separated, no header
curl -s -X POST "$A2/glossary/import" -H "api_key: ${ALPHA2_API_KEY}" -H "Content-Type: application/json" \
  -d '{"source_language": "eng", "target_language": "swh", "csv": "grace,neema\nlove,upendo"}'
```

## Bible area (`/api/v3/bible`)

Accounts with Bible access only; others get 404 on every route. All Bible use is free: drafts carry no cost and no credit check. Main routes:

| Endpoint | What it does |
|---|---|
| `GET/POST /bible/projects`, `GET/PATCH/DELETE /bible/projects/{id}` | Projects (`name`, `language`, `target_language`); one project shows all 66 books and drafting progress |
| `POST /bible/source-texts` | Upload source books: JSON `{format: "sfm" or "vref", content, language, target_language, versification, project}` (the last two optional), or multipart `files` (SFM files, a zipped Paratext project, or one vref file) |
| `GET /bible/source-texts/{id}` | A book's chapter grid |
| `POST /bible/source-texts/{id}/drafts` | Draft chapters: `{"chapters": [1, 2]}`, optional `engine` |
| `GET /bible/drafts/{job_id}` | A draft's lines (poll its `status` as for a translation) |
| `GET /bible/source-texts/{id}/usfm`, `GET /bible/drafts/{job_id}/usfm` | The drafted book, or one draft, as USFM |

SFM uploads need `versification`, Paratext's number (1 Original, 2 Septuagint, 3 Vulgate, 4 English, 5 Russian Protestant, 6 Russian Orthodox). See the OpenAPI spec for corpus material (`/bible/corpus/...`) and the Paratext routes.

## Errors and limits

Errors are `{"detail": "..."}`, written to be shown to a person.

- **401**: no key, or a key that doesn't match an active user.
- **400**: the pair or engine isn't supported, there's nothing to translate, or the job is over 1,000,000 words.
- **402**: out of credit or over the monthly limit. The message names the page to add a card or raise the limit.
- **403**: the user must accept changed terms on the website first, or the route is for the web pages only.
- **404**: not yours, or (Bible routes) no Bible access.
- **409**: the job is still running, or its text was purged.
- **429**: throttled, with a `Retry-After` header. Per user: 60 submits and 600 reads a minute, and at most 5 translation jobs running at once.
- **503**: the translation service is unavailable; try again shortly.

## Notes

- Submits return at once; the work happens in the background. Always poll or stream.
- Small jobs finish in seconds; thousands of lines take minutes. Don't poll faster than every few seconds.
- Save fetched JSON and audio to a scratch directory, not into a repo, unless the user asks to keep it.
