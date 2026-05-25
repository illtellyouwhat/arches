# docs/SITREP

This folder contains Phil's personal working documentation for getting Arches running
locally on WSL. It is intentionally left unpolished — the install logs reflect the actual
process of setting the environment up, including every problem encountered and how it was
resolved. That context is here on purpose.

---

## Contents

| File | What it is |
|------|------------|
| `onboarding.md` | Start here. Step-by-step guide for cloning the repo and reaching a running dev server from scratch on WSL. |
| `sitrep.sh` | Run this after setup: `bash docs/SITREP/sitrep.sh`. Checks every required dependency, service, and config value. Exits 0 only if everything is ready. |
| `documentation-bootstrap.md` | Meta-guide for replicating this documentation pattern in another repo. Drop it in `docs/SITREP/` of a new project and use it to prime Claude to build a sitrep and onboarding doc for that repo. |
| `../WSL-uv-docker-install-log.md` | Full install log for the native WSL setup: system packages, uv sync, settings_local.py, webpack build sequence, and every issue hit along the way. |
| `../WSL-docker-only-install-log.md` | Full install log for the Docker-only build experiment: Dockerfile rewrites, runtime failures, and entrypoint fixes. Reference only — not the active dev pattern. |
