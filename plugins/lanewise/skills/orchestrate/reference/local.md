# Local lane: models on this machine (Ollama, LM Studio)

For two kinds of work:

- content that must not leave the machine (a client's data, logs with secrets): summarize, classify, extract, search;
- simple text processing (difficulty ≤ 2) at no cost, chiefly when the paid lanes are TIGHT or low.

Not for: anything with several steps, code changes, reviews, reading the project on its own, difficulty above 2. The
lane is not an agent: one request with the prompt and the text of the given files, one answer. No tools, no writes.

## Setup

1. `orch local scan` — the backends found, their installed models and whether each fits in memory now
   (`GPU`, `GPU+RAM`, `no`, at a 16k context). `--start` also lists the models of a server that is down (it starts it
   for the scan and stops it); `--json` for data. Ollama's cloud models are listed as `cloud — never used`.
2. `orch profile set local <name> --opt small=ollama:<id> --opt medium=lmstudio:<id>`
3. `orch profile use local <name> --default`

Without `small` or `medium` the lane is unavailable. Other profile fields (`--opt FIELD=VALUE`):

| Field | Default | Meaning |
|---|---|---|
| `max_ctx` | 32768 | the largest context a run may ask for |
| `max_output` | 4096 | the room for the answer (and for thinking) |
| `ram_reserve_gb` | 6 | RAM left to everything else |
| `ollama_url` | `OLLAMA_HOST`, else `http://127.0.0.1:11434` | loopback addresses only |
| `lmstudio_url` | the port `lms server status` reports, else 1234 | loopback addresses only |
| `ollama_models` | `OLLAMA_MODELS`, else the Ollama app's "Model location" | the model folder of an `ollama serve` orch starts |
| `rules` | off | `yes`: also send the executor role and the project rules (large for a small model) |

## Running

    orch run local --model small --effort low --mode analysis --input <path> [--input <glob>] --prompt-file F

- `--model`: `small`, `medium`, `ollama:<id>` or `lmstudio:<id>`.
- `--input`: a file or a glob, relative to `--cd`; every file the model needs, since it can open none itself.
- `--effort`: `low` turns thinking off (or takes the lowest level), `medium` and `high` set it.
- `--mode write` is refused.
- The context is the estimate of the input (characters / 3.5) plus `max_output`, in steps of 4096, at least 8192. An
  input that does not fit ends the run (exit 1) with the numbers: split it, or raise `max_ctx`. Nothing is truncated.

## Private runs

Content the operator says must not leave the machine: do not read it, not even a part of it, to write the prompt —
name the files with `--input` and add `--private`.

- `orch` prints only the outcome line, the STATUS word the answer starts with, the token counts and the path of
  `output.md`. Do not read that file: it is for the operator. The answer goes into no log, message or summary.
- No other lane and no fallback: if the run cannot happen, wait or ask the operator.
- A cloud model is refused. On LM Studio a private run goes on only when `lms link status` clearly says LM Link is off
  (LM Link can serve a localhost request on another device): `lms link disable`, or use Ollama.
- The inputs' paths and the prompt are yours and are not secret to this session: keep the content out of both.

## Memory and servers

- Before loading, the model must fit: its size × 1.15 plus 0.1 GB per 1024 tokens of context (0.2 above 14B
  parameters) against the free VRAM plus the free RAM above the reserve. Else exit 75, `CAPACITY`.
- One local run at a time: a second one ends with exit 75.
- A server that is down is started for the run and stopped after it (`ollama serve` with `OLLAMA_NO_CLOUD=1`;
  `lms server start`, and the daemon only if it was down); one that is up is left up. A model the run loaded is
  unloaded after it; one that was already loaded stays.
- Ollama: a server orch starts gets the desktop app's model folder (its "Model location"), which plain `ollama serve`
  would not see. The app's own server may listen on the whole network ("Expose Ollama to the network"): the lane still
  talks to it on loopback only, but other devices can then use it too.
- LM Studio: without a headless daemon, `lms server start` opens the LM Studio app itself, and `lms daemon down` will
  not close it; when the app was not running before, the run closes it again.
- The first load reads the whole model from disk: from a hard disk that is a minute or more for a few GB. Keep the
  models you use most on an SSD.
- Exit 75 from this lane records no availability block: `PROFILE_OFF` (no model set) or `CAPACITY` (memory, a server
  that does not start, another run).
