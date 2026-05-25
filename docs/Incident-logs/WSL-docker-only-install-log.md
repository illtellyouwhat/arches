# Arches Docker Build Log
## From First Attempt to Working Container

---

## Overview

**Goal:** Get a local instance of `archesproject/arches` running on Windows 11 with WSL Ubuntu using Docker.  
**Repo:** `https://github.com/archesproject/arches`  
**Branch:** `dev/8.2.x` (active alpha development branch)  
**Environment:** Windows 11 → WSL Ubuntu → Docker Desktop

**Meta note:** This process started with Google AI assistance, hit a wall due to repeated LLM errors on the same lines, then continued with Claude. Both the technical failures and the AI-switching decision are logged here because understanding where and why tools fail is part of the learning.

---

## Step 1: Initial Clone and First Build Attempt

**Command:**
```bash
git clone https://github.com/archesproject/arches
cd arches
docker-compose up --build
```

**Result:** Build failed immediately.

---

## Failure 1: `get-pip.py` Incompatibility

The Dockerfile fetched pip's installer from a live URL. That URL had been updated to require Python 3.10+. The container was running Python 3.8.

### Attempt 1 — Change URL to legacy Python 3.8 path
```dockerfile
curl https://bootstrap.pypa.io/pip/3.8/get-pip.py -o get-pip.py
```
> **Result:** Failed — the URL returned an HTML page because the original URL `https://pypa.io` was a redirect shortcut that downloaded the homepage, not the script. Python tried to execute HTML and threw `SyntaxError: invalid syntax at <!DOCTYPE html>`.

### Attempt 2 — Add `-sL` flags to follow redirects
```dockerfile
curl -sL https://bootstrap.pypa.io/pip/3.8/get-pip.py -o get-pip.py
```
> **Result:** Partially worked — flags correct, but the URL was still wrong in one of the two Dockerfile stages (multi-stage build has two `get-pip.py` calls).

### ✓ Final Fix — Correct URL in both stages
```dockerfile
curl -sL https://bootstrap.pypa.io/pip/3.8/get-pip.py -o get-pip.py \
&& python3.8 get-pip.py
```
Applied to both the `wheelbuilder` stage and the runtime stage.

**Why it worked:** The versioned path `/pip/3.8/get-pip.py` is a frozen archive maintained by the Python packaging authority specifically for old Python versions. The default path serves the latest version which dropped 3.8 support.

---

## Failure 2: Deprecated `pip wheel -b` Flag

After pip installed, the build tried to compile packages using a flag that no longer exists.

### ✓ Fix — Remove the `-b /tmp` flag
```dockerfile
# Before
RUN pip3 wheel --no-cache-dir -b /tmp gunicorn

# After
RUN pip3 wheel --no-cache-dir gunicorn
```

**Why:** The `-b` (build directory) flag was removed from modern pip. pip now manages temp directories automatically.

---

## Failure 3: Dockerfile Syntax — `RUN` Treated as Shell Argument

While removing the `-b` flag, a backslash was accidentally left at the end of a line. Docker chained the next `RUN` instruction into the same shell command, causing pip to try to install a package named "RUN".

**Error:** `Could not find a version that satisfies the requirement pip3`

### ✓ Fix — Remove trailing backslash before new RUN block
```dockerfile
# Wrong — backslash chains RUN into the previous command
&& python3.8 get-pip.py \
RUN pip3 wheel ...

# Correct — no backslash closes the block cleanly
&& python3.8 get-pip.py

RUN pip3 wheel ...
```

**Why:** In Dockerfiles, `\` is a line continuation character. It tells Docker "this command continues on the next line." A `\` before a new `RUN` keyword causes Docker to pass "RUN" to the shell as a string argument rather than recognizing it as a new Docker instruction.

---

## Failure 4: NodeSource GPG Key — Keyserver Blocked

The Dockerfile used Ubuntu's keyserver to fetch the NodeSource signing key over HKP protocol (port 11371). WSL/Docker/Windows firewall environments typically block non-standard ports.

**Error:** `gpg: keyserver receive failed: Server indicated a failure`

### Attempt 1 — Change keyserver port to 80
```dockerfile
apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys 1655A0AB68576280
```
> **Result:** Failed with `gpg: could not parse keyserver URL` — a typo was introduced during editing, producing `hkp://://ubuntu.com` instead of `hkp://keyserver.ubuntu.com:80`. The double colon/slash caused GPG to reject the URL entirely.

### Attempt 2 — Fix the typo and retry
```dockerfile
apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys 1655A0AB68576280
```
> **Result:** Failed with `gpg: keyserver receive failed: Server indicated a failure` — the URL was now correct but the connection itself was still failing. The keyserver was either down or the WSL network was blocking the connection.

### Attempt 3 — Try `trusted=yes` to bypass GPG entirely (Google AI suggestion)
```dockerfile
echo "deb [trusted=yes] https://deb.nodesource.com/node_10.x bionic main" > /etc/apt/sources.list.d/nodesource.list
```
> **Result:** Not attempted — before applying this, we verified the NodeSource repo was alive (`curl -sI` returned HTTP 200), meaning the problem was purely the GPG key delivery mechanism, not the repo itself. `trusted=yes` would have worked but skips security verification entirely.

### ✓ Final Fix — Fetch GPG key directly over HTTPS, bypass keyserver
```dockerfile
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource.gpg.key | gpg --dearmor -o /usr/share/keyrings/nodesource.gpg \
&& echo "deb [signed-by=/usr/share/keyrings/nodesource.gpg] https://deb.nodesource.com/node_10.x bionic main" > /etc/apt/sources.list.d/nodesource.list
```

**Why it worked:** Fetching the key over HTTPS (port 443) bypasses the blocked HKP port entirely. HTTPS is always open. The modern `gpg --dearmor` + `signed-by` pattern also replaces the deprecated `apt-key add` method.

---

## Decision: Switch from Google AI to Claude

At this point the Google AI conversation was repeatedly regenerating malformed keyserver URLs — specifically producing `hkp://://ubuntu.com` instead of `hkp://keyserver.ubuntu.com:80` across multiple attempts. The model explained this as "attention slips" but attributed it to context window size, which was inaccurate. The actual failure mode was token-level sampling instability on dense repetitive punctuation strings (`:`, `/`, `//`).

The full conversation was brought into Claude. Key differences in the approach that followed:
- Verified the NodeSource repo was actually alive before suggesting fixes
- Read the actual Dockerfile contents before suggesting any changes
- Identified the branch as a pre-release alpha (`dev/8.2.x`, version `8.2.0a2`)
- Recognized that line-by-line patching was treating symptoms, not root cause

---

## Failure 5: Root Cause Identified — Stale Base Image

Checking `pyproject.toml` revealed the real problem:

```bash
grep "requires-python" ~/github/work/arches/pyproject.toml
# requires-python = ">=3.12"
```

The Dockerfile was built on Ubuntu 18.04 (Bionic) with Python 3.8. The actual codebase required Python 3.12. Every failure up to this point was a downstream consequence of this fundamental mismatch.

**Ubuntu 18.04 ecosystem status at time of this setup (May 2026):**
- Ubuntu 18.04: EOL April 2023
- Python 3.8: EOL October 2024
- NodeSource bionic repos: GPG key rotated, infrastructure unreliable
- PostgreSQL bionic-pgdg: HTTP 404 — completely removed

**Decision:** Rewrite the Dockerfile from scratch targeting the correct modern stack.

---

## The Rewrite

**New stack decisions:**
- Base image: `ubuntu:22.04` (Jammy) — supported until 2027
- Python: `3.12` — matches `pyproject.toml`
- Node: `20.x` — current LTS (determined after further failures below)
- pip bootstrap: default `https://bootstrap.pypa.io/get-pip.py` piped to `python3.12`
- GPG handling: modern `gpg --dearmor` + `signed-by` pattern throughout

The rewritten Dockerfile was pasted directly into WSL using nano to avoid Windows↔WSL filesystem issues.

---

## Failure 6: tzdata Interactive Prompt Hung the Build

Switching to Ubuntu 22.04 triggered `tzdata` to prompt interactively for timezone during install. Inside a Docker build there's no terminal — the build hung indefinitely waiting for input that could never arrive.

### Attempt 1 — Respond interactively
> **Result:** Input not received by the container. Build hung for hours.

### Attempt 2 — Kill with Ctrl+C, rely on `ENV DEBIAN_FRONTEND=noninteractive`
> **Result:** The ENV variable wasn't taking effect early enough when tzdata was pulled in as a dependency of another package.

### ✓ Final Fix — Set inline and pre-configure tzdata explicitly
```dockerfile
RUN DEBIAN_FRONTEND=noninteractive apt-get install -y make software-properties-common tzdata \
    && ln -fs /usr/share/zoneinfo/America/New_York /etc/localtime \
    && dpkg-reconfigure --frontend noninteractive tzdata
```

**Why it worked:** Setting `DEBIAN_FRONTEND` inline on the command guarantees it's active regardless of when apt pulls in tzdata. Pre-creating the timezone symlink and running `dpkg-reconfigure` tells the system the timezone is already configured, suppressing the prompt.

---

## Failure 7: `python3-pip` Pulled In Wrong Python Version

Installing `python3-pip` via apt caused Python 3.10 to be installed as a dependency (Ubuntu 22.04's default Python). When `python-ldap` tried to compile its C extension, the compiler looked for Python 3.10 headers instead of 3.12.

**Error:** `fatal error: Python.h: No such file or directory` (looking in `/usr/include/python3.10`)

### ✓ Fix — Remove `python3-pip`, bootstrap pip explicitly against Python 3.12
```dockerfile
# Remove python3-pip from BUILD_DEPS entirely

# After apt-get install:
&& curl -fsSL https://bootstrap.pypa.io/get-pip.py | python3.12

# Run pip through the explicit binary:
RUN python3.12 -m pip wheel --no-cache-dir gunicorn \
    && python3.12 -m pip wheel --no-cache-dir django-auth-ldap
```

**Why:** `python3-pip` installs pip for Ubuntu's default Python, not the version you specify. Using `python3.12 -m pip` guarantees pip runs under — and compiles against — the correct interpreter and its headers.

---

## Failure 8: No Versioned get-pip.py for Python 3.12

Tried to use the same versioned bootstrap URL pattern used for Python 3.8.

**Verification:**
```bash
curl -fsSL https://bootstrap.pypa.io/pip/3.12/get-pip.py | head -2
# curl: (22) The requested URL returned error: 404
```

### ✓ Fix — Use the default URL
```dockerfile
curl -fsSL https://bootstrap.pypa.io/get-pip.py | python3.12
```

**Why:** The versioned legacy paths only exist for old Python versions that needed special handling. Python 3.12 is fully supported by the current default script.

---

## Failure 9: curl Not Found in Stage 2

Stage 2 tried to use `curl` to fetch GPG keys before `curl` was installed. It was listed in `RUN_DEPS` but `apt-get install` hadn't run yet.

**Error:** `/bin/sh: 1: curl: not found`

### ✓ Fix — Install curl and gnupg in a separate RUN before the main block
```dockerfile
RUN apt-get update -y && apt-get install -y --no-install-recommends curl gnupg
```

**Why:** Stage 2 starts completely clean — it inherits no installed packages from Stage 1. Only files explicitly copied with `COPY --from=wheelbuilder` carry over. Tools needed before the main install block must be installed first.

---

## Failure 10: NodeSource `node_18.x` No Release File for jammy

**Verification:**
```bash
curl -sI https://deb.nodesource.com/node_18.x/dists/jammy/Release | head -3
# HTTP/2 404

curl -sI https://deb.nodesource.com/node_20.x/dists/nodistro/Release | head -3  
# HTTP/2 200
```

NodeSource restructured their repository layout — they moved from distro-specific paths to a universal `nodistro` distribution name.

### ✓ Fix — Update Node version and distribution name
```dockerfile
echo "deb [signed-by=/usr/share/keyrings/nodesource.gpg] https://deb.nodesource.com/node_20.x nodistro main" > /etc/apt/sources.list.d/nodesource.list
```

---

## Failure 11: `package.json` Path Wrong

**Error:** `COPY failed: file not found in build context: stat arches/install/package.json`

**Investigation:**
```bash
ls ~/github/work/arches/arches/install/
# No package.json — project restructured, moved to repo root
ls ~/github/work/arches/
# package.json is here
```

### ✓ Fix — Update COPY path and WORKDIR
```dockerfile
COPY ./package.json ${ARCHES_ROOT}/package.json
WORKDIR ${ARCHES_ROOT}
RUN npm install
```

---

## Current State

Build is progressing past all previous failure points. npm install running.


---

## Failure 12: `git` Not Installed in Stage 2

npm requires git to fetch dependencies referenced by git URLs rather than the npm registry.

**Error:** `npm error syscall spawn git` / `An unknown git error occurred`

### ✓ Fix — Add `git` to Stage 2 `RUN_DEPS`
```dockerfile
RUN_DEPS=" \
    ...
    git \
"
```

---

## Failure 13: Rust Linker `cc` Not Found — Stage 2 Missing Build Tools

During `pip install -e ".[dev]"`, a dev dependency (`maturin`) attempted to compile Rust code. Stage 2 had no C compiler installed.

**Error:** `error: linker 'cc' not found`

**What's happening:** The `--no-binary :all:` flag on the pip install command forces pip to compile every package from source. Some packages in the dev dependency chain use `maturin` as their build backend, which compiles Rust code and requires a C linker.

**Note for later:** `--no-binary :all:` is worth revisiting. Removing it would let pip use pre-built wheels where available, avoiding the need for Rust/cargo in Stage 2 and significantly speeding up the build.

### ✓ Fix — Add `build-essential` to Stage 2 `RUN_DEPS`
```dockerfile
RUN_DEPS=" \
    ...
    git \
    build-essential \
"
```

---

## Failure 14: Typo — `build-essntial`

The package name was mistyped when editing, causing apt to fail silently with a package-not-found error.

**Error:** `E: Unable to locate package build-essntial`

### ✓ Fix — Correct with sed (no editor needed)
```bash
sed -i 's/build-essntial/build-essential/' ~/github/work/arches/Dockerfile
grep "build-ess" ~/github/work/arches/Dockerfile  # verify
```

**Why sed here:** Faster and safer than opening nano for a single character fix. The `-i` flag edits the file in place. Using `grep` immediately after confirms the change landed correctly before rebuilding.


---

## Failure 15: Missing `python3.12-dev` in Stage 2

Same root cause as Failure 7 but in Stage 2. `cffi` needs Python headers to compile its C extension.

**Error:** `fatal error: Python.h: No such file or directory`

### ✓ Fix — Add `python3.12-dev` to Stage 2 `RUN_DEPS`
```bash
sed -i 's/build-essential \\/build-essential \\\n        python3.12-dev \\/' ~/github/work/arches/Dockerfile
```

---

## Failure 16: Duplicate Entries in Stage 1 `BUILD_DEPS`

The sed command added `python3.12-dev` and `libffi-dev` after every occurrence of the target string, creating duplicates in Stage 1.

### ✓ Fix — Remove duplicates by targeting specific line numbers
```bash
grep -n "python3.12-dev\|libffi-dev" ~/github/work/arches/Dockerfile  # find line numbers
sed -i '35d' ~/github/work/arches/Dockerfile  # delete specific duplicate line
```

**Lesson:** `sed -i 's/pattern/replacement/'` replaces every match in the file. When a pattern appears in multiple places (both stages), the replacement happens in all of them. Always verify with `grep -n` after any sed substitution.

---

## Failure 17: Missing `libffi-dev` in Stage 2

`cffi` wraps the C FFI library and needs its headers (`ffi.h`) to compile.

**Error:** `fatal error: ffi.h: No such file or directory`

### ✓ Fix — Add `libffi-dev` to Stage 2 `RUN_DEPS`
```bash
sed -i 's/python3.12-dev \\/python3.12-dev \\\n        libffi-dev \\/' ~/github/work/arches/Dockerfile
```

---

## Failure 18: Missing `pkg-config` and `libssl-dev`

The `cryptography` package compiles Rust code that wraps OpenSSL. It needs both `pkg-config` (to locate the OpenSSL installation) and `libssl-dev` (the OpenSSL development headers).

**Error:** 
```
The pkg-config command could not be found.
Could not find directory of OpenSSL installation
Make sure you also have the development packages of openssl installed. For example, libssl-dev on Ubuntu
```

### ✓ Fix — Add both to Stage 2 `RUN_DEPS`
```bash
sed -i 's/        libffi-dev \\/        libffi-dev \\\n        pkg-config \\\n        libssl-dev \\/' ~/github/work/arches/Dockerfile
```

Both packages landed in Stage 1 as well due to the sed pattern matching both stages — acceptable since Stage 1 also compiles C extensions.


---

## Failure 19: `django-revproxy==0.13.0` — Wheel-Only Package, No Source Distribution

`0.13.0` exists on PyPI but only as a pre-built wheel — no source distribution was published. `--no-binary :all:` requires pip to compile from source, so pip couldn't satisfy the requirement even though the package exists.

**Error:** `Could not find a version that satisfies the requirement django-revproxy==0.13.0`

This was the forcing function for a decision we'd been deferring.

### Decision: Remove `--no-binary :all:`

This flag was left in place deliberately through earlier failures to expose every package that needed system-level compilation — teaching us exactly what Stage 2 needed. Having now discovered a package with no source distribution at all, continuing with the flag became impossible rather than just slow.

**What we learned from keeping it:**
- Stage 2 needed `build-essential`, `python3.12-dev`, `libffi-dev`, `pkg-config`, `libssl-dev`
- Many packages (`cryptography`, `rapidfuzz`, `cffi`) were compiling Rust/C unnecessarily when pre-built wheels exist
- One package (`django-revproxy==0.13.0`) has no source distribution at all

### ✓ Fix
```bash
sed -i 's/pip install -e "\.\[dev\]" --no-binary :all:/pip install -e ".[dev]"/' ~/github/work/arches/Dockerfile
```


---

## Runtime Failures (Post-Build) — docker-compose up

At this point the Docker image built successfully. The following failures occurred at runtime when starting the containers.

---

## Runtime Failure 1: Native PostgreSQL Blocking Port 5432

WSL was running a native PostgreSQL instance on port 5432, preventing the Docker db container from binding to it.

**Error:** `failed to bind host port 0.0.0.0:5432/tcp: address already in use`

### ✓ Fix
```bash
sudo service postgresql stop
sudo docker-compose up
```

**Lesson:** Docker maps container ports to host ports. If something is already using that port on the host (WSL counts as the host here), Docker can't bind to it.

---

## Runtime Failure 2: Elasticsearch Python Client — Missing `scheme` Argument

The `elasticsearch-py` 8.x client requires a `scheme` field in the host config dict. The old format `{"host": "...", "port": ...}` worked in 7.x but the 8.x client's stricter `NodeConfig` dataclass requires `scheme` explicitly.

**Error:** `TypeError: NodeConfig.__init__() missing 1 required positional argument: 'scheme'`

**Root cause:** `docker/settings_local.py` was building the ES hosts config in the old format.

### ✓ Fix — Add `scheme` to the hosts dict
```bash
sed -i 's/{"host": get_env_variable("ESHOST"), "port": ELASTICSEARCH_HTTP_PORT}/{"host": get_env_variable("ESHOST"), "port": ELASTICSEARCH_HTTP_PORT, "scheme": "http"}/' ~/github/work/arches/docker/settings_local.py
```

---

## Runtime Failure 3: Elasticsearch Container Version Mismatch

`docker-compose.yml` was pinned to `elasticsearch:7.5.1` but `pyproject.toml` requires `elasticsearch>=8.19.1`. The Python client and server versions must be compatible.

### ✓ Fix — Update docker-compose.yml to ES 8.x
```bash
sed -i 's/image: elasticsearch:7.5.1/image: elasticsearch:8.17.0/' ~/github/work/arches/docker-compose.yml
```

Also added `xpack.security.enabled=false` to the ES environment block — ES 8.x enables security (TLS + auth) by default, which would require additional configuration for local dev:
```bash
sed -i '85a\        - "xpack.security.enabled=false"' ~/github/work/arches/docker-compose.yml
```

**Note:** Old docker-compose (1.29.2) can't handle ES 8.x image metadata — required `docker-compose down -v` to remove old volumes before restarting.

---

## Runtime Failure 4: Port Type Error — String vs Int

The `ESPORT` environment variable comes in as a string from Docker. The elasticsearch-py 8.x client requires `port` to be an integer.

**Error:** `TypeError: '<' not supported between instances of 'str' and 'int'`

### ✓ Fix — Cast port to int in settings_local.py
```bash
sed -i 's/ELASTICSEARCH_HTTP_PORT = get_env_variable("ESPORT")/ELASTICSEARCH_HTTP_PORT = int(get_env_variable("ESPORT"))/' ~/github/work/arches/docker/settings_local.py
```

---

## Runtime Failure 5: Elasticsearch `discovery.seed_hosts` Null Value

ES 8.x rejects an empty `discovery.seed_hosts=` environment variable that ES 7.x silently ignored.

**Error:** `ElasticsearchParseException: null-valued setting found for key [discovery.seed_hosts]`

### ✓ Fix — Remove the empty env var from docker-compose.yml
```bash
sed -i '/- discovery.seed_hosts=/d' ~/github/work/arches/docker-compose.yml
```


---

## Runtime Failure 6: Missing Redis Cache Backend

Arches 8.2 requires a cache backend that supports rate-limiting. Django's default in-memory cache (`LocMemCache`) doesn't qualify.

**Error:** `Arches: (arches.E001) Cache backend does not support rate-limiting`

### ✓ Fix — Add Redis service to docker-compose.yml and configure settings

Added Redis service to `docker-compose.yml`:
```bash
sed -i '2a\    redis:\n      container_name: redis\n      image: redis:7\n      ports:\n        - "6379:6379"' ~/github/work/arches/docker-compose.yml
```

Added cache config to `docker/settings_local.py`:
```bash
cat >> ~/github/work/arches/docker/settings_local.py << 'SETTINGS'

CACHES = {
    "default": {
        "BACKEND": "django.core.cache.backends.redis.RedisCache",
        "LOCATION": "redis://redis:6379/0",
    }
}
SETTINGS
```

---

## Runtime Failure 7: PostgreSQL 12 — Version Too Old

Django 6.0 (used by Arches 8.2) requires PostgreSQL 14+. The `db` container was pinned to `kartoza/postgis:12.0`.

**Error:** `django.db.utils.NotSupportedError: PostgreSQL 14 or later is required (found 12.2)`

### ✓ Fix — Upgrade db image to PostgreSQL 16
```bash
sed -i 's/image: kartoza\/postgis:12.0/image: kartoza\/postgis:16-3.4/' ~/github/work/arches/docker-compose.yml
```

Required wiping the old data volume — PostgreSQL stores data in version-specific directories, so old volumes are incompatible with new versions:
```bash
sudo docker-compose down -v
sudo docker-compose run arches setup_arches
```

**Note:** `kartoza/postgis` tag format is `postgres_version-postgis_version`. Tag `16-3.4` is PostgreSQL 16 with PostGIS 3.4.


---

## Runtime Failure 8: Missing `redis` Python Package + Missing `user_permission` Cache

Two related issues surfaced together:

**Issue 1:** Django's Redis cache backend requires the `redis` Python package, which wasn't installed in the virtualenv.

**Error:** `ModuleNotFoundError: No module named 'redis'`

**Issue 2:** Arches expects a second named cache called `user_permission` in addition to `default`. Django's cache system allows multiple named backends — Arches uses `user_permission` specifically for permission checking.

**Error:** `InvalidCacheBackendError: The connection 'user_permission' doesn't exist`

### ✓ Fix 1 — Add `redis` package to Dockerfile virtualenv install (line 95)
```bash
sed -i 's/&& pip install requests \\/\&\& pip install requests \\\n    \&\& pip install redis \\/' ~/github/work/arches/Dockerfile
```

### ✓ Fix 2 — Add `user_permission` cache to `settings_local.py`
Used Python directly to do a multiline string replacement safely:
```python
python3 -c "
content = open('/home/phil/github/work/arches/docker/settings_local.py').read()
old = '''CACHES = {
    \"default\": {
        \"BACKEND\": \"django.core.cache.backends.redis.RedisCache\",
        \"LOCATION\": \"redis://redis:6379/0\",
    }
}'''
new = '''CACHES = {
    \"default\": {
        \"BACKEND\": \"django.core.cache.backends.redis.RedisCache\",
        \"LOCATION\": \"redis://redis:6379/0\",
    },
    \"user_permission\": {
        \"BACKEND\": \"django.core.cache.backends.redis.RedisCache\",
        \"LOCATION\": \"redis://redis:6379/1\",
    },
}'''
open('/home/phil/github/work/arches/docker/settings_local.py', 'w').write(content.replace(old, new))
"
```

Note: Redis database numbers (0, 1) are logical partitions within a single Redis instance — no additional configuration needed.

**Why Python instead of sed here:** Multiline string replacements in sed require complex escaping. Using Python's `str.replace()` is cleaner and less error-prone for multi-line blocks.


---

## Runtime Failure 9: Missing `webpack-stats.json` — Frontend Assets Not Built

Gunicorn was running but every page request crashed because webpack hadn't compiled the frontend assets.

**Error:** `FileNotFoundError: webpack/webpack-stats.json`

**What webpack-stats.json is:** When webpack compiles frontend assets (TypeScript, Vue components, CSS), it generates a stats file that Django's `webpack_loader` package uses to find the compiled asset URLs. Without it, Django can't render any page.

### ✓ Fix — Add webpack build step to Dockerfile after npm install
```bash
sed -i '88a\RUN npm run build_development' ~/github/work/arches/Dockerfile
```

---

## Build Failure 20: ESLint Path Mismatch — `dev/8.2.x` Branch Restructuring

`npm run build_development` runs eslint before webpack. The eslint command in `package.json` targets `arches/app/src` but the actual source files live at `arches/app/src/arches/` — one level deeper. This is a broken config in the alpha branch that hasn't been fixed yet.

**Error:** `No files matching the pattern "arches/app/src" were found`

**Important note for development:** When actively developing on this codebase, you should run `npm run build_development` (with the linting checks) before committing code. The eslint and TypeScript checks exist to enforce code quality. Bypassing them in Docker is acceptable for building a container but **do not skip them in your development workflow**.

### ✓ Fix — Run webpack directly, bypassing eslint/ts checks
```bash
sed -i 's/RUN npm run build_development/RUN npx cross-env webpack --config .\/webpack\/webpack.config.dev.js/' ~/github/work/arches/Dockerfile
```

**Why this is acceptable for Docker:** The container build just needs compiled assets. Linting is a developer workflow concern, not a build requirement. The broken eslint path is a bug in `dev/8.2.x` that should be reported to the team.


---

## Runtime Failure 10: Redis Not in `depends_on` — Hostname Resolution Failure

When running `docker-compose run arches setup_arches`, the arches container couldn't resolve the `redis` hostname because Redis wasn't in its `depends_on` list and therefore wasn't started or connected to the same network.

**Error:** `redis.exceptions.ConnectionError: Error -3 connecting to redis:6379. Temporary failure in name resolution`

**Why this happens:** `docker-compose run` only starts services listed in the target service's `depends_on`. Services not listed aren't started and aren't on the same Docker network, so hostname resolution fails entirely.

### ✓ Fix — Add redis to arches `depends_on`
```bash
# sed can't match across newlines — use line number targeting instead
sed -i '38a\        - redis' ~/github/work/arches/docker-compose.yml
```

---

## Pre-emptive Fix: Elasticsearch `vm.max_map_count` for WSL

Elasticsearch 8.x requires the kernel parameter `vm.max_map_count=262144`. WSL doesn't set this by default and ES will crash with bootstrap errors without it.

**Set it immediately (takes effect now):**
```bash
sudo sysctl -w vm.max_map_count=262144
```

**Make it persistent across WSL restarts:**
```bash
echo "vm.max_map_count=262144" | sudo tee -a /etc/sysctl.conf
```

If WSL ignores `/etc/sysctl.conf` (it sometimes does), add the `sysctl` command to `~/.bashrc` as a fallback.

---

---

# Session 2 — Webpack Build-Time vs Runtime / Entrypoint Fixes

**Session start state:** Docker image was building. Webpack step (`npx cross-env webpack`) was running during rebuild.

---

## Build Failure 21: webpack Config Not Found — Wrong Execution Order

**Error:**
```
[webpack-cli] Failed to load '/web_root/arches/webpack/webpack.config.dev.js' config
[webpack-cli] Error: Cannot find module '/web_root/arches/webpack/webpack.config.dev.js'
```

**Investigation — locate the actual file:**
```bash
find ~/github/work/arches -name "webpack.config*.js" 2>/dev/null
# /home/phil/github/work/arches/webpack/webpack.config.dev.js   ← exists at repo root
ls ~/github/work/arches/arches/webpack/
# no webpack dir there
```

**Two root causes identified:**

**Cause 1 — Ordering:** The Dockerfile ran webpack *before* `COPY . ${ARCHES_ROOT}`. Only `package.json` had been copied at that point — the `webpack/` directory didn't exist yet in the container.

```dockerfile
COPY ./package.json ${ARCHES_ROOT}/package.json   # only this
RUN npm install
RUN npx cross-env webpack ...                      # webpack.config.dev.js DOESN'T EXIST YET
...
COPY . ${ARCHES_ROOT}                              # source arrives here — too late
```

**Cause 2 — Architecture:** Even with correct ordering, webpack *cannot* run at image build time. Confirmed by reading `webpack/webpack.common.js`:

```js
const rawData = fs.readFileSync(
    Path.join(__dirname, "..", "frontend_configuration", "webpack-metadata.json")
);
```

webpack requires `frontend_configuration/webpack-metadata.json`, which is auto-generated by Django's `ArchesAppConfig.ready()` at application startup. No running Django process = no metadata file = webpack fails unconditionally at build time.

**Confirmed via `arches/apps.py`:**
```python
from arches.app.utils.frontend_configuration_utils.generate_frontend_configuration import (
    generate_frontend_configuration,
)

class ArchesAppConfig(AppConfig):
    def ready(self):
        generate_frontend_configuration()  # writes frontend_configuration/ on every startup
```

**Confirmed `frontend_configuration/` is generated, not source:**
```bash
cat ~/github/work/arches/.gitignore | grep -i "frontend_config"
# frontend_configuration    ← in .gitignore, never committed
```

### ✓ Fix — Remove webpack from Dockerfile entirely, move to entrypoint.sh

**Dockerfile changes:**
```bash
# Removed: RUN npx cross-env webpack --config ./webpack/webpack.config.dev.js
# Removed: RUN npm install --include=peer  (Node 20/npm 7+ installs peerDeps automatically)
# Added: COPY ./package-lock.json before npm install
# Changed: npm install → npm ci  (lockfile-strict, reproducible)
```

Final npm section in Dockerfile:
```dockerfile
COPY ./package.json ${ARCHES_ROOT}/package.json
COPY ./package-lock.json ${ARCHES_ROOT}/package-lock.json
WORKDIR ${ARCHES_ROOT}
RUN npm ci
# webpack NOT run here — requires Django-generated frontend_configuration/webpack-metadata.json
# webpack runs at container startup via entrypoint.sh build_frontend()
```

---

## entrypoint.sh Fix 1: `PACKAGE_JSON_FOLDER` Wrong Path

The entrypoint had `PACKAGE_JSON_FOLDER=${ARCHES_ROOT}/arches/install` — pointing to a path from an older Arches version. In 8.x `package.json` lives at repo root.

```bash
sed -i 's|PACKAGE_JSON_FOLDER=${ARCHES_ROOT}/arches/install|PACKAGE_JSON_FOLDER=${ARCHES_ROOT}|g' \
    ~/github/work/arches/docker/entrypoint.sh
```

Both the `if` and `else` branches were updated.

---

## entrypoint.sh Fix 2: `set_dev_mode()` Calls Non-Existent `setup.py`

```bash
# Old — setup.py was removed in modern Python packaging
python ${ARCHES_ROOT}/setup.py develop

# Fix
sed -i 's|python ${ARCHES_ROOT}/setup.py develop|echo "Dev mode: package already installed as editable via pip install -e in Dockerfile"|' \
    ~/github/work/arches/docker/entrypoint.sh
```

`pip install -e ".[dev]"` in the Dockerfile already handles editable install. `setup.py develop` is the legacy equivalent, removed when projects migrated to `pyproject.toml`.

---

## entrypoint.sh Fix 3: Add `build_frontend()` Function

Added new function to `entrypoint.sh` in the `#### Run` section:

```bash
build_frontend() {
    echo ""
    echo ""
    echo "----- BUILDING FRONTEND ASSETS -----"
    echo ""
    cd_arches_root
    # Trigger Django's AppConfig.ready() which auto-generates
    # frontend_configuration/webpack-metadata.json (required by webpack)
    python manage.py shell -c "print('frontend configuration generated')"
    # Now compile the webpack bundle
    npx cross-env webpack --config ./webpack/webpack.config.dev.js
}
```

And wired into `run_arches()`:
```bash
run_arches() {
    init_arches
    init_npm_components
    if [[ "${DJANGO_MODE}" == "DEV" ]]; then
        set_dev_mode
    fi
    run_custom_scripts
    build_frontend          # ← added here
    if [[ "${DJANGO_MODE}" == "DEV" ]]; then
        run_django_server
    ...
```

---

## docker-compose.yml Fix: Mode and Debug Settings

```bash
# Switch to DEV mode for active development and debugging
sed -i 's/DJANGO_MODE=PROD/DJANGO_MODE=DEV/' ~/github/work/arches/docker-compose.yml
sed -i 's/DJANGO_DEBUG=False/DJANGO_DEBUG=True/' ~/github/work/arches/docker-compose.yml

# Also updated compose file version
# version: '2' → version: '3.8'
```

**Why DEV mode:** `PROD` mode runs gunicorn and `collectstatic`. `DEV` mode runs Django's built-in dev server which is easier to debug and doesn't require static files to be fully compiled first. Use `DEV` until the full stack is confirmed working, then switch back to `PROD`.

---

## Rebuild Triggered

```bash
cd ~/github/work/arches && docker compose build --no-cache 2>&1 | tee ~/arches-build-$(date +%Y%m%d-%H%M).log
```

**Status:** Running. Awaiting result.
