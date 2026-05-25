# Onboarding: Arches on WSL (uv + Docker Services)

Arches is an open-source geospatial information system for cultural heritage management built on Django 6 + Elasticsearch. "Working" means you can open `http://localhost:8000/` in a browser and the Arches home page loads.

**Architecture for this setup:** Three backing services (PostgreSQL, Elasticsearch, Redis) run as Docker containers. The Python application and Node toolchain run **natively in WSL** — not inside Docker. `uv` manages the Python virtualenv; `npm` manages the frontend assets.

Run `bash docs/SITREP/sitrep.sh` when you finish each section — all required checks must pass before you start the server.

---

## Prerequisites

### WSL Ubuntu 24.04

These instructions target WSL Ubuntu 24.04 on Windows 11. WSL 2 is required (WSL 1 does not support Docker networking properly).

Verify: `wsl --list --verbose` should show your Ubuntu distro with `VERSION 2`.

### Docker

Docker Desktop (recommended) or Docker Engine in WSL. The application itself does **not** run in Docker — you only need Docker to host the three backing services.

Verify: `docker info` should return without error. If it requires sudo, either add yourself to the `docker` group or prepend `sudo` wherever `docker` appears below.

```bash
# One-time: add yourself to the docker group (requires logout/login to take effect)
sudo usermod -aG docker $USER
```

In WSL without Docker Desktop, the daemon does not start automatically. Start it manually each session:

```bash
sudo service docker start
```

### uv

`uv` is the Python package manager for this project. Do not use `pip` directly.

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
# Restart your shell or: source $HOME/.cargo/env
uv --version   # verify
```

### Node 22

Node is required to compile frontend assets. Install via NodeSource:

```bash
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt-get install -y nodejs
node --version   # should print v22.x.x
```

---

## Step 1 — Clone

```bash
git clone https://github.com/archesproject/arches
cd arches
git checkout dev/8.2.x
```

All subsequent commands assume your working directory is the repo root.

---

## Step 2 — Install System Build Dependencies

These native packages are required to compile the Python C extensions (`psycopg2`, `python-ldap`, `cffi`, `cryptography`) and provide the GIS libraries Django's backend needs even though PostgreSQL itself runs in Docker.

```bash
sudo apt-get update
sudo apt-get install -y \
  libpq-dev \
  libldap2-dev \
  libsasl2-dev \
  postgresql-16-postgis-3 \
  python3.12-dev
```

**What each installs:**
- `libpq-dev` — C headers for `psycopg2` (PostgreSQL client library)
- `libldap2-dev` + `libsasl2-dev` — headers for `python-ldap` (LDAP auth)
- `postgresql-16-postgis-3` — PostGIS 3 extension, pulls in GDAL and geospatial libs needed by Django's GIS backend
- `python3.12-dev` — Python 3.12 C headers for any extension that compiles against the interpreter

---

## Step 3 — Configure vm.max_map_count for Elasticsearch

Elasticsearch 8.x requires the kernel's `vm.max_map_count` to be at least 262144. The default in WSL is too low and ES will crash at startup without this.

```bash
# Set immediately (survives until next WSL restart)
sudo sysctl -w vm.max_map_count=262144

# Make it persistent across WSL restarts
echo "vm.max_map_count=262144" | sudo tee -a /etc/sysctl.conf
```

If `/etc/sysctl.conf` is ignored by your WSL version, add the `sysctl` line to `~/.bashrc` as a fallback.

---

## Step 4 — Start Docker Backing Services

`docker-compose.yml` contains only the three backing services — it is always safe to run:

```bash
sudo docker compose up -d
```

**First-time setup only:** the `db` container runs an initialization script that creates the `template_postgis` template. This takes 30–60 seconds. **Do not proceed until PostgreSQL reports it is ready** — connecting before it finishes causes Django to crash with `server closed the connection unexpectedly`:

```bash
sudo docker logs db 2>&1 | grep -E "ready to accept|init process complete"
# Wait until you see:
# PostgreSQL init process complete; ready for start up.
# database system is ready to accept connections
```

On subsequent sessions the data is already in the volume so startup is immediate.

Verify all three are running:

```bash
sudo docker ps --format "table {{.Names}}\t{{.Status}}"
# db            Up X seconds
# elasticsearch Up X seconds
# redis         Up X seconds
```

**On subsequent sessions:**

```bash
sudo docker compose up -d
```

---

## Step 5 — Install Python Dependencies

```bash
uv sync --group dev
```

This creates `.venv/`, resolves all dependencies from `pyproject.toml` and `uv.lock`, and compiles `psycopg2` from source. It should complete without errors if Step 2 succeeded.

---

## Step 6 — Create arches/settings_local.py

`arches/settings.py` is committed upstream and has settings that don't match the local Docker setup. Override them with a `settings_local.py` file that is auto-imported at startup.

Create `arches/settings_local.py` with exactly these contents:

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

**Why these overrides are necessary:**

| Setting | Default in settings.py | Correct for local Docker |
|---|---|---|
| `DATABASES.PASSWORD` | `"postgis"` | `"postgres"` — the kartoza Docker image uses `POSTGRES_PASS=postgres` |
| `ELASTICSEARCH_HOSTS[0].scheme` | `"https"` | `"http"` — local ES container has TLS disabled |
| `CACHES.user_permission` | not defined | Required — Arches 8.2 raises `InvalidCacheBackendError` without it |
| `CACHES.default` | `LocMemCache` | Redis — `LocMemCache` rejected at startup (doesn't support rate-limiting) |

---

## Step 7 — Install Node Dependencies

```bash
npm ci
```

Uses `package-lock.json` for a reproducible install. Audit warnings are pre-existing and non-blocking.

---

## Step 8 — Initialize the Database

**Skip this step if you already have an initialized `arches` database** (e.g., you are re-onboarding with an existing Docker volume). If in doubt, run it — `--force` is safe to run on an already-initialized database.

```bash
uv run python manage.py setup_db --force
```

This creates the `arches` database, applies all migrations, and loads initial reference data. It takes several minutes.

---

## Step 9 — Build Frontend Assets

webpack requires `frontend_configuration/webpack-metadata.json`, which Django auto-generates when it starts. This file is in `.gitignore` and never committed — it must be generated locally.

**Step 9a — Generate the metadata file:**

```bash
uv run python manage.py shell -c "pass"
```

Any Django management command triggers `ArchesAppConfig.ready()`, which writes `frontend_configuration/webpack-metadata.json`.

**Step 9b — Compile the webpack bundle:**

```bash
npx cross-env webpack --config ./webpack/webpack.config.dev.js
```

This takes ~30–60 seconds and produces ~29 MB of compiled JS/CSS assets. You should see "compiled successfully" at the end.

---

## Step 10 — Run the Sitrep

```bash
bash docs/SITREP/sitrep.sh
```

All `[FAIL]` items must be resolved before proceeding. `[WARN]` items are informational and do not block the server. Do not start the server until the sitrep exits with code 0.

---

## Step 11 — Start the Server

```bash
uv run python manage.py runserver
```

Open `http://localhost:8000/` — the Arches home page should load.

---

## Day-to-Day Workflow

### Starting up (new WSL session)

```bash
# 1. Start Docker (WSL only — not needed if Docker Desktop auto-starts)
sudo service docker start

# 2. Set vm.max_map_count (if not in /etc/sysctl.conf or .bashrc)
sudo sysctl -w vm.max_map_count=262144

# 3. Start backing services
sudo docker compose up -d

# 4. (Optional) Verify environment
bash docs/SITREP/sitrep.sh

# 5. Start the app
uv run python manage.py runserver
```

> **FYI — first boot vs. every other boot:** The first time the `db` container is created it runs a PostGIS initialization script that takes 30–60 seconds. On every subsequent startup the data is already in the Docker volume and the container is ready almost immediately. The slow first-boot wait is a one-time event per machine (or whenever you wipe the volume with `docker compose down -v`).

### Stopping

```bash
# Stop the Django server: Ctrl+C in the terminal where it's running

# Stop Docker services when done for the day (optional — saves memory)
sudo docker compose stop
```

### After pulling new code

```bash
git pull

# If pyproject.toml changed:
uv sync --group dev

# If package-lock.json changed:
npm ci

# If there are new migrations:
uv run python manage.py migrate

# Rebuild frontend if JS/Vue/CSS source changed:
uv run python manage.py shell -c "pass"   # regenerate webpack-metadata.json
npx cross-env webpack --config ./webpack/webpack.config.dev.js

# Verify
bash docs/SITREP/sitrep.sh
```

### When you only need to rebuild the frontend

```bash
uv run python manage.py shell -c "pass"
npx cross-env webpack --config ./webpack/webpack.config.dev.js
```

---

## Incident Reference

| File | What went wrong |
|---|---|
| `docs/WSL-uv-docker-install-log.md` | Full native WSL setup: system packages, uv sync, settings_local.py, webpack build sequence |
| `docs/WSL-docker-only-install-log.md` | Full Docker build history: Dockerfile rewrites, runtime failures, entrypoint fixes |

---

## Troubleshooting Quick Reference

| Symptom | Likely cause | Fix |
|---|---|---|
| `OperationalError: connection to server ... server closed the connection unexpectedly` | PostgreSQL still initializing — `template_postgis` not ready yet | `sudo docker logs db \| grep "ready to accept"` then wait and retry |
| `OperationalError: password authentication failed for user "postgres"` | `settings_local.py` missing or DB password is `"postgis"` | Set `PASSWORD: "postgres"` in `arches/settings_local.py` |
| `TypeError: NodeConfig.__init__() missing 1 required positional argument: 'scheme'` | Elasticsearch host config missing `scheme` field | Add `"scheme": "http"` to `ELASTICSEARCH_HOSTS` in `settings_local.py` |
| `InvalidCacheBackendError: The connection 'user_permission' doesn't exist` | `CACHES` dict missing the `user_permission` key | Add `user_permission` Redis entry to `CACHES` in `settings_local.py` |
| `Arches: (arches.E001) Cache backend does not support rate-limiting` | `CACHES.default` is `LocMemCache` (Django default) | Set `CACHES.default` to `RedisCache` in `settings_local.py` |
| `FileNotFoundError: webpack/webpack-stats.json` | webpack has not been compiled | `npx cross-env webpack --config ./webpack/webpack.config.dev.js` |
| `Error: Cannot find module '...webpack-metadata.json'` | webpack ran before Django's `AppConfig.ready()` generated the metadata file | Run `uv run python manage.py shell -c "pass"` first, then webpack |
| `error starting container: failed to bind host port 0.0.0.0:5432/tcp: address already in use` | Native PostgreSQL running on WSL port 5432 | `sudo service postgresql stop` |
| `That port is already in use` on `manage.py runserver` | An old Docker `arches` container or another process holds port 8000 | `sudo docker stop arches` or `kill $(lsof -ti :8000)` |
| Elasticsearch container exits immediately on WSL | `vm.max_map_count` too low | `sudo sysctl -w vm.max_map_count=262144` |
| `redis.exceptions.ConnectionError` | Redis container not running or not started before the app | `sudo docker start redis` |
| `ModuleNotFoundError: No module named 'redis'` | `redis` package not installed | `uv sync --group dev` (it is in `pyproject.toml`) |
| `fatal error: Python.h: No such file or directory` during `uv sync` | `python3.12-dev` not installed | `sudo apt-get install -y python3.12-dev` |
| `psycopg2` compile error during `uv sync` | `libpq-dev` not installed | `sudo apt-get install -y libpq-dev` |
