# Arches UV Install Log
## Native WSL Setup Without Docker

---

## Overview

**Goal:** Run `archesproject/arches` natively on WSL Ubuntu using `uv` as the sole Python package manager — no Docker for the application layer.  
**Repo:** `https://github.com/archesproject/arches`  
**Branch:** `dev/8.2.x` (version `8.2.0a2`)  
**Environment:** Windows 11 → WSL Ubuntu 24.04  
**Starting point:** Docker image already working (see `arches-docker-build-log.md`). Docker containers for PostgreSQL, Elasticsearch, and Redis left running as backing services.

**Prior context used:** The Docker build log was the primary reference. Key findings it provided:
- System packages needed to compile Python extensions (psycopg2, cffi, cryptography, python-ldap)
- Redis is required for rate-limiting — `LocMemCache` is rejected at startup
- webpack cannot run at image/install time — requires Django's `AppConfig.ready()` to generate `frontend_configuration/webpack-metadata.json` first
- Elasticsearch 8.x requires `scheme` explicitly in the host config dict

---

## Starting Environment

| Component | Status |
|---|---|
| Python 3.12.3 | installed |
| uv 0.8.4 | installed |
| Node 22.19.0 | installed |
| Elasticsearch 8.17.0 | running (Docker container) |
| PostgreSQL 16.2 | running (Docker container, port 5432) |
| Redis 7 | running (Docker container, port 6379) |
| PostGIS | not installed natively (not needed — using Docker PG) |
| libpq-dev, libldap2-dev, libsasl2-dev | not installed |
| python3.12-dev | not installed |
| `.venv` | did not exist |
| `uv.lock` | did not exist |

---

## Step 1: Install System Build Dependencies

```bash
sudo apt-get update
sudo apt-get install -y \
  libpq-dev \
  libldap2-dev \
  libsasl2-dev \
  postgresql-16-postgis-3 \
  redis-server \
  python3.12-dev
```

**What each package is for:**
- `libpq-dev` — C headers for `psycopg2` (PostgreSQL client)
- `libldap2-dev` — C headers for `python-ldap` (LDAP auth support)
- `libsasl2-dev` — SASL headers, also required by python-ldap
- `postgresql-16-postgis-3` — PostGIS extension for PostgreSQL 16 (pulled in GDAL and its deps as transitive dependencies)
- `redis-server` — Redis, required for the rate-limiting cache backend
- `python3.12-dev` — Python 3.12 C headers for compiling any extension that builds against the interpreter

**Note:** `postgresql-16-postgis-3` pulled in a large set of geospatial libraries (`libgdal34t64`, `libgeos`, `libproj25`, etc.) as transitive dependencies. These are needed by Django's GIS backend even though the database itself is running in Docker.

**Note:** `redis-server` installed successfully but `systemctl start redis-server` fails in WSL (systemd not running). The Docker Redis container on port 6379 was already serving, so no further action was needed.

---

## Step 2: Add Missing `redis` Package to `pyproject.toml`

`pyproject.toml` did not include `redis` as a dependency, but Django's `RedisCache` backend (`django.core.cache.backends.redis.RedisCache`) requires it at runtime. In the Docker setup this was patched in via a Dockerfile `pip install redis` line — for the native install it belongs in `pyproject.toml`.

**Edit:** Added to the `dependencies` list in `pyproject.toml`:
```toml
"redis>=4.0.0",
```

---

## Step 3: Create the uv Virtual Environment and Install

```bash
uv sync --group dev
```

This single command:
- Created `.venv` using Python 3.12.3
- Resolved all dependencies
- Compiled `psycopg2==2.9.11` from source (using the `libpq-dev` headers from Step 1)
- Installed 88 packages
- Generated `uv.lock`

No failures. `psycopg2` built cleanly on the first attempt because `libpq-dev` and `python3.12-dev` were already installed.

---

## Step 4: Create `arches/settings_local.py`

The default `arches/settings.py` has two problems for local dev:

1. `ELASTICSEARCH_HOSTS` uses `scheme: https` but the local/Docker ES instance runs without TLS
2. `DATABASES` uses password `postgis` but the Docker PostgreSQL container was configured with `POSTGRES_PASS=postgres`
3. `CACHES` defaults to `LocMemCache` which Arches 8.2 rejects at startup (doesn't support rate-limiting)

`arches/settings.py` auto-imports `arches/settings_local.py` if it exists:
```python
try:
    from .settings_local import *
except ImportError:
    ...
```

**Created `arches/settings_local.py`:**
```python
DATABASES = {
    "default": {
        "ENGINE": "django.contrib.gis.db.backends.postgis",
        "NAME": "arches",
        "USER": "postgres",
        "PASSWORD": "postgres",
        "HOST": "localhost",
        "PORT": "5432",
        "POSTGIS_TEMPLATE": "template_postgis",
        "OPTIONS": {
            "options": "-c cursor_tuple_fraction=1",
        },
    }
}

ELASTICSEARCH_HOSTS = [
    {"scheme": "http", "host": "localhost", "port": 9200}
]

CACHES = {
    "default": {
        "BACKEND": "django.core.cache.backends.redis.RedisCache",
        "LOCATION": "redis://localhost:6379/0",
    },
    "user_permission": {
        "BACKEND": "django.core.cache.backends.redis.RedisCache",
        "LOCATION": "redis://localhost:6379/1",
    },
}

ALLOWED_HOSTS = ["localhost", "127.0.0.1"]
```

**Note on the Docker password:** The Docker compose file uses `POSTGRES_PASS=postgres` (kartoza image convention) while `settings.py` defaults to `postgis`. These are different — always check your compose file rather than assuming the default.

**Note on `user_permission` cache:** Must be defined explicitly. Arches looks up this named cache connection by key; if it's absent Django raises `InvalidCacheBackendError: The connection 'user_permission' doesn't exist`.

---

## Step 5: Verify Django Configuration

```bash
uv run python manage.py check
```

Output: 3 warnings, 0 errors. Warnings were about missing static file directories (`arches/media`, `arches/media/build`, `node_modules`) — all expected before npm install and non-blocking for the dev server.

---

## Step 6: Install Node Dependencies

```bash
npm ci
```

Uses `package-lock.json` for a reproducible install. Completed without errors (audit warnings are pre-existing and non-blocking).

---

## Step 7: Build Frontend Assets

webpack requires `frontend_configuration/webpack-metadata.json`, which is auto-generated by `ArchesAppConfig.ready()` each time Django starts. It is in `.gitignore` and never committed.

**Step 7a — Generate the metadata file:**
```bash
uv run python manage.py shell -c "print('frontend config generated')"
```

Running any Django management command triggers `AppConfig.ready()`, which calls `generate_frontend_configuration()` and writes `frontend_configuration/webpack-metadata.json`.

**Step 7b — Compile the webpack bundle:**
```bash
npx cross-env webpack --config ./webpack/webpack.config.dev.js
```

Result: compiled successfully in ~32 seconds, ~29 MB of JS/CSS assets.

**Why this ordering matters:** webpack reads `frontend_configuration/webpack-metadata.json` at startup. If the file doesn't exist (i.e., Django has never run), webpack fails immediately with a module-not-found error. Always run a Django management command before webpack on a fresh checkout.

---

## Step 8: Start the Dev Server

```bash
uv run python manage.py runserver
```

HTTP 200 at `http://localhost:8000/`.

---

## Issues Encountered

### Issue 1: Wrong PostgreSQL Password

**Symptom:** Django couldn't connect to the database.  
**Root cause:** `arches/settings.py` defaults to `PASSWORD: "postgis"` but the Docker container was initialized with `POSTGRES_PASS=postgres`.  
**Fix:** Override `DATABASES` in `settings_local.py` with `"PASSWORD": "postgres"`.

---

### Issue 2: Port 8000 Already in Use

**Symptom:** `manage.py runserver` exited immediately with "That port is already in use."  
**Root cause:** An old `getty/arches:5.0` Docker container was occupying port 8000.  
**Fix:** Tested on port 8001 first (`manage.py runserver 8001`) to confirm the app worked, then stopped the old Docker container and switched back to 8000.

---

### Issue 3: Redis `systemctl` Fails in WSL

**Symptom:** `sudo service redis-server start` returned an error about the control process exiting with error code.  
**Root cause:** WSL doesn't run systemd, so systemctl-based service management fails.  
**Non-issue:** The Docker Redis container was already listening on port 6379, so no action was needed. For a fully Docker-free setup, start Redis directly: `redis-server --daemonize yes`.

---

## Database State

The `arches` database in the Docker PostgreSQL container was already fully initialized from the earlier Docker setup (tables created, initial data loaded via `manage.py setup_db --force`). No re-initialization was needed.

If starting from a fresh database, run:
```bash
uv run python manage.py setup_db --force
```

---

## Startup Sequence (Summary)

For each new WSL session, the services need to be running before starting Django:

```bash
# Backing services (if using Docker)
sudo docker start db elasticsearch redis

# OR for fully native (if PostgreSQL and Redis are installed locally):
# sudo service postgresql start
# redis-server --daemonize yes
# elasticsearch (must be started separately, requires vm.max_map_count=262144)

# Frontend (only needed when JS/CSS source changes)
uv run python manage.py shell -c "pass"   # regenerates webpack-metadata.json if needed
npx cross-env webpack --config ./webpack/webpack.config.dev.js

# App
uv run python manage.py runserver
```

---

## What uv Replaced

| Docker step | Native equivalent |
|---|---|
| `pip install -e ".[dev]"` in Dockerfile | `uv sync --group dev` |
| Dockerfile `pip install redis` | Added `redis>=4.0.0` to `pyproject.toml`, picked up by `uv sync` |
| `RUN npm ci` in Dockerfile | `npm ci` (unchanged) |
| `entrypoint.sh build_frontend()` | Manual `manage.py shell` + `npx webpack` |
| Docker env vars for DB/ES/Redis config | `arches/settings_local.py` |
