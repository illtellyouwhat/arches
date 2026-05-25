# SITREP & Onboarding Documentation Bootstrap

This document is a priming guide for Claude. Drop it into any repo alongside the
project's setup logs or incident docs, then ask Claude to build a sitrep and onboarding
document following these instructions.

---

## What you are building

Two files:

| File | Purpose |
|------|---------|
| `docs/Phil/sitrep.sh` | Executable health-check script. Run after cloning to verify the environment is ready. |
| `docs/Phil/onboarding.md` | Step-by-step guide for a newcomer to go from zero to running server. |

These are personal working documents, not upstream project docs. They live in `docs/Phil/`
and are not intended for general contributors.

---

## The concept: hacktivation energy

A sitrep (situation report) exists to lower the "hacktivation energy" — the amount of
effort a newcomer must spend before they get something working. Instead of guessing
whether their setup is correct, they run one script and get a clear answer.

Key properties:
- **Diagnostic, not prescriptive.** It checks; it does not install or configure.
- **Human-readable plaintext.** One `[OK]` / `[FAIL]` / `[WARN]` line per check.
- **Actionable on failure.** Every `[FAIL]` includes a fix hint — ideally a command.
- **Non-blocking warnings.** Distinguish between things that will break the server
  (`[FAIL]`) and things worth knowing but not blocking (`[WARN]`).
- **Exit code contract.** Exits `0` only if all required checks pass. Scripts and CI
  can rely on this.

---

## Step 1 — Read the existing documentation before writing anything

Before writing a single line of the sitrep, Claude must read:

1. **All setup/incident/log docs in `docs/Phil/`** — these record exactly what broke,
   why, and what the fix was. Every recurring problem is a candidate for a check.
2. **The project's `.env.example`** (or equivalent) — identifies required configuration
   keys.
3. **`pyproject.toml` / `package.json`** — identifies required Python/Node versions.
4. **`manage.py` or equivalent entrypoint** — identifies the correct way to start the
   project and any flags that are always required.
5. **Any `docker-compose.yml` or `Dockerfile`** — identifies container names, ports,
   images, and volume patterns.
6. **The current `.env`** (if present) — shows what is actually configured locally.

The goal is to understand the "success state" — the bare minimum conditions under which
`the server starts and serves a real response`. Every check in the sitrep should map
to a condition that, if absent, prevents reaching that state.

---

## Step 2 — Identify the success state

Write out the success state as a plain list before coding. Example structure:

```
To run the server successfully, ALL of the following must be true:
  1. Runtime (uv/node/etc) is installed and on PATH
  2. Dependencies are installed (.venv / node_modules)
  3. The database container is running
  4. The database is accepting connections on the expected port
  5. .env exists and contains all required keys
  6. The database schema exists (migrations have been applied)
  7. Any required site/config records point to localhost, not production URLs
  8. The port the server listens on is free
  9. A framework-level health check passes (e.g. manage.py check)
```

Anything in the setup docs that caused a mysterious error is a candidate for an
additional check.

---

## Step 3 — Build sitrep.sh

### Shell choice

Use `bash`. It runs before any project toolchain exists, which matters — you cannot
use a Python script to diagnose a broken Python environment.

### Required scaffolding

Every sitrep should have:

```bash
#!/usr/bin/env bash
set -uo pipefail   # NOT set -e — we want all checks to run even if earlier ones fail

PASS=0; FAIL=0; WARN=0

# Colour output — degrade gracefully if stdout is not a tty
if [ -t 1 ]; then
  C_GREEN="\033[0;32m"; C_RED="\033[0;31m"; C_YELLOW="\033[0;33m"
  C_CYAN="\033[0;36m";  C_BOLD="\033[1m";   C_RESET="\033[0m"
else
  C_GREEN=""; C_RED=""; C_YELLOW=""; C_CYAN=""; C_BOLD=""; C_RESET=""
fi

ok()   { printf "${C_GREEN}[OK]${C_RESET}   %s\n" "$1"; PASS=$((PASS+1)); }
fail() { printf "${C_RED}[FAIL]${C_RESET} %s\n" "$1"; FAIL=$((FAIL+1))
         [ -n "${2:-}" ] && printf "       ${C_YELLOW}→ %s${C_RESET}\n" "$2"; }
warn() { printf "${C_YELLOW}[WARN]${C_RESET} %s\n" "$1"; WARN=$((WARN+1))
         [ -n "${2:-}" ] && printf "       → %s\n" "$2"; }
info() { printf "${C_CYAN}[INFO]${C_RESET} %s\n" "$1"; }
section() { printf "\n${C_BOLD}── %s ──${C_RESET}\n" "$1"; }
```

Always end with:

```bash
if [ $FAIL -eq 0 ]; then
  printf "\n${C_GREEN}${C_BOLD}All required checks passed.${C_RESET}\n"
  printf "Start the server:\n  <the exact command to run the server>\n\n"
  exit 0
else
  printf "\n${C_RED}${C_BOLD}%d check(s) failed.${C_RESET}\n" "$FAIL"
  printf "Setup reference: docs/Phil/local-dev.md\n\n"
  exit 1
fi
```

### Standard sections (adapt as needed)

Every sitrep should include sections in this order:

1. **Environment** — detect OS/WSL/Mac/Linux, print shell, user, working directory.
   Use `grep -qi microsoft /proc/version` for WSL detection.
2. **Runtime(s)** — check each required runtime is installed and meets version
   requirements (`uv`, `node`, `ruby`, etc). Check deps are installed
   (`.venv`, `node_modules`, `vendor/`, etc).
3. **Services** — check each required service is reachable (Docker daemon, database
   container, Redis, etc). For Docker: try without sudo first, then `sudo -n`
   (non-interactive — won't hang waiting for a password). Check container status
   (`running` / `exited` / `missing`) and give different fix hints for each.
4. **Configuration** — check the config file (`.env`, `.env.local`, etc) exists and
   contains each required key. Warn on keys that are present but known to have no
   effect (e.g. a variable that is read too late to matter).
5. **Database** — check connectivity, then check the schema exists (query a known
   table). Check that any site/hostname records point to localhost rather than a
   production URL.
6. **Ports** — check the server port is free. Be smart: if the port is in use by the
   project's own process (e.g. `manage.py`), report it as `[OK] — already running`,
   not `[FAIL]`.
7. **Framework health check** — run the framework's own check command if one exists
   (e.g. `manage.py check`, `rails server --help`, `cargo check`). Capture and show
   the last few lines of output on failure.

### Platform-specific handling

Docker behaves differently across environments:

```bash
# sudo timeout: use sudo -n (non-interactive) to avoid hanging
if docker info &>/dev/null 2>&1; then
  DOCKER_CMD="docker"
elif sudo -n docker info &>/dev/null 2>&1; then
  DOCKER_CMD="sudo docker"
else
  # Check if socket exists — distinguishes "daemon down" from "sudo expired"
  if [ -S /var/run/docker.sock ]; then
    warn "Docker socket found but not accessible without password"
  else
    fail "Docker daemon not running" "sudo service docker start"
  fi
fi
```

For WSL specifically: Docker requires `sudo service docker start` each session unless
the user is in the `docker` group or Docker Desktop is running. Always note this in the
fix hint.

### Volume safety check (Docker projects)

If the project uses a Docker container with a database, check that a volume is actually
mounted. A container recreated without `-v` will silently start with empty data:

```bash
VOL=$($DOCKER_CMD inspect <container> --format '{{range .Mounts}}{{.Name}}{{end}}')
if [ -z "$VOL" ]; then
  warn "No named volume mounted — recreating this container without -v will lose all data"
fi
```

---

## Step 4 — Build onboarding.md

### Structure

```
# Onboarding: Getting <Project> Running Locally

<One paragraph: what the project is and what "working" looks like.>

Run `bash docs/Phil/sitrep.sh` when you are done — all required checks must pass.

## Prerequisites
  (one subsection per dependency — install commands for WSL/Linux AND macOS)

## Step 1 — Clone
## Step 2 — Create the database / service containers
## Step 3 — Create the config file (.env or equivalent)
## Step 4 — Install language dependencies
## Step 5 — Install frontend dependencies (if applicable)
## Step 6 — Set up the database (migrations / seed data)
## Step 7 — Run the sitrep
## Step 8 — Start the server
## Step 9 — (Optional) Watch frontend assets

## Day-to-day workflow
  (starting up / stopping / after pulling new code)

## Incident reference
  (table: filename → one-line description of what went wrong)

## Troubleshooting quick reference
  (table: symptom → likely cause → fix command)
```

### Rules for the troubleshooting table

Every row must be derived from something that actually broke during setup — either
documented in the incident logs or encountered during the session. Do not invent rows.
The symptom column should be the exact error message or browser behaviour a newcomer
would see, not an abstract description.

### Notes on config file documentation

Always include the full current contents of `.env` (or equivalent) in `onboarding.md`.
This is the single most important thing to get right and the most common thing that is
missing or wrong for a newcomer. Note any keys whose absence causes non-obvious failures
(see the `SECRET_KEY` / `ELEVATE_COOKIE_SALT` pattern documented in this repo).

### The sitrep as the gate

The onboarding doc must position the sitrep as a required step before starting the
server — not an optional verification. The framing should be: "if the sitrep does not
pass, do not proceed to starting the server."

---

## What to name the files

| File | Location |
|------|----------|
| Sitrep script | `docs/Phil/sitrep.sh` |
| Onboarding guide | `docs/Phil/onboarding.md` |
| This bootstrap guide | `docs/Phil/SITREP/documentation-bootstrap.md` |
| Incident / log docs | `docs/Phil/YYYY-MM-DD-NN-short-description.md` |
| Day-to-day reference | `docs/Phil/local-dev.md` |

---

## What NOT to include in the sitrep

- **Setup steps.** The sitrep checks; it does not configure. If a check fails, it
  points to the fix — it does not run the fix.
- **Full test suites.** The sitrep is a smoke test. It asks "is the environment ready?"
  not "does the application behave correctly?"
- **Secrets or passwords.** The sitrep may read `.env` to extract a DATABASE_URL, but
  it should never print secret values to stdout.
- **Assumptions about a specific machine.** Volume hashes, absolute paths outside the
  repo, and machine-specific port choices should be read from config, not hardcoded.

---

## Reference implementation

A complete reference implementation of both files exists at:

```
docs/Phil/sitrep.sh
docs/Phil/onboarding.md
```

in the `hypha` repo (HyphaApp/hypha). That repo also has four incident logs in
`docs/Phil/` that show the kinds of problems a sitrep should catch, and a
`local-dev.md` that serves as the day-to-day maintenance reference.
