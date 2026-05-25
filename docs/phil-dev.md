# Maintenance

## Docker Services

Defined in `docker-compose.yml` at the repo root. Five services:

| Container       | Image                        | Port  | Purpose               |
|-----------------|------------------------------|-------|-----------------------|
| `arches`        | built from `./Dockerfile`    | 8000  | Django app (gunicorn) |
| `db`            | kartoza/postgis:16-3.4       | 5432  | PostgreSQL + PostGIS  |
| `elasticsearch` | elasticsearch:8.17.0         | 9200  | Search index          |
| `redis`         | redis:7                      | 6379  | Cache / task queue    |
| `nginx`         | cvast/cvast-nginx:1.2.0      | 80/443| Reverse proxy         |

Named volumes (persist across restarts): `postgres-data`, `elasticsearch-data`, `arches-log`, `arches-static`.

---

## Start / Stop

```bash
# Start all services (detached)
docker-compose up -d

# Stop all services (keep data volumes)
docker-compose down

# Stop and wipe all volumes — DESTROYS all data including the Postgres database
docker-compose down -v
```


---

## Local Dev (manage.py)

Docker does **not** start automatically when you run `manage.py`. Start the backing services first, then Django:

```bash
docker-compose up -d db elasticsearch redis
uv run python manage.py runserver
```

The `arches` and `nginx` containers are only needed when running the fully containerized stack.

---

## Logs

```bash
docker-compose logs -f arches
docker-compose logs -f db
docker-compose logs -f elasticsearch
```

---

## Changing Python Dependencies

Dependencies live in `pyproject.toml`. After editing:

```bash
# Rebuild the arches image and restart the container
docker-compose up -d --build arches
```

The Dockerfile runs `pip install -e ".[dev]"` inside the image, so a rebuild picks up any changes to `pyproject.toml`.

For local (non-Docker) work, use `uv`:

```bash
uv add <package>          # add a runtime dep
uv add --dev <package>    # add a dev dep
```

---

## Changing JS/npm Dependencies

Dependencies live in `package.json` / `package-lock.json`. After editing either file:

```bash
docker-compose up -d --build arches
```

The Dockerfile runs `npm ci` during the build, so the new lockfile is picked up automatically.

---

## Connect to Postgres

```bash
docker exec -it db psql -U postgres -d arches
```
