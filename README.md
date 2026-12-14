# LiquidFeedback 4.x on Docker

[![Docker Hub](https://img.shields.io/badge/Docker%20Hub-liquid--feedback--v4.2.2-2496ED?logo=docker&logoColor=white)](https://hub.docker.com/r/radualexandrugrigorescu/liquid-feedback-v4.2.2)
![Image size](https://img.shields.io/docker/image-size/radualexandrugrigorescu/liquid-feedback-v4.2.2/1.0.0)
![License](https://img.shields.io/badge/license-MIT-green)

A production-ready Docker image and Compose stack for **[LiquidFeedback](https://liquidfeedback.com/)**, the open-source platform for online deliberation and decision-making.

Upstream publishes no Docker image for the 4.x series, only manual install instructions for a Debian server with systemd. This project packages that setup into containers, so the whole platform deploys with one command.

| Component | Version |
|---|---|
| LiquidFeedback Core | 4.2.2 |
| LiquidFeedback Frontend | 4.0.0 |
| WebMCP (web framework) | 2.2.1 |
| Moonbridge (HTTP server) | 1.1.3 |
| PostgreSQL | 16 |

> **Unofficial build.** This is not maintained by the LiquidFeedback authors (Public Software Group e. V.).

---

## Quick start

```bash
git clone https://github.com/radu-alexandru-grigorescu/liquidfeedback-docker.git
cd liquidfeedback-docker
cp .env.example .env        # then edit .env: set POSTGRES_PASSWORD and LF_BASE_URL
docker compose up -d
```

Open <http://localhost:8080/>.

**First admin account:** set `LF_ADMIN_INVITE_CODE=<secret>` in `.env` before the first start (or set it and run `docker compose up -d` again). Click *No account yet?*, register with that code, then remove it from `.env`. The code is only created while the member table is empty.

To build the image from source instead of pulling it from Docker Hub:

```bash
docker compose up -d --build
```

---

## Architecture

```
               HTTPS                        HTTP :8080 (127.0.0.1 only)
  Browser ───────────▶ Reverse proxy ───────────────────────▶ app container
                       (nginx / Caddy /                        ├─ Moonbridge + WebMCP frontend
                        Traefik, not included)                 └─ lf_update loop (every 5 s)
                                                                        │ libpq
                                                                        ▼
                                                               postgres container
                                                               (internal network only,
                                                                data in ./data)
```

On start, the app container's entrypoint:

1. waits until PostgreSQL accepts connections,
2. loads the database schema (`core.sql`) if the database is empty,
3. seeds the default `system_setting` and `contingent` rows if they are missing,
4. creates the admin invite code if one is configured and no members exist,
5. runs `lf_update` once, then keeps running `lf_update`, `lf_update_issue_order` and `lf_update_suggestion_order` in a background loop,
6. starts the web frontend in the foreground under `tini`, so signals and child processes are handled properly.

---

## Configuration

All settings come from `.env` (see [`.env.example`](.env.example)). Nothing is baked into the image.

| Variable | Default | Purpose |
|---|---|---|
| `POSTGRES_PASSWORD` | *(required)* | Database password. Only applied when `./data` is first created; change it later with `ALTER USER`. |
| `POSTGRES_USER` / `POSTGRES_DB` | `lf` / `liquid_feedback` | Database user and name |
| `LF_BASE_URL` | `http://localhost:8080/` | Public URL, must end with `/`. Use `https://` in production. |
| `LF_INSTANCE_NAME` | `LiquidFeedback` | Name shown in the page title |
| `LF_SERVICE_PROVIDER` | *(empty)* | HTML shown as the site operator (imprint) |
| `LF_ADMIN_INVITE_CODE` | *(empty)* | Invite code for the first admin account |
| `LF_BIND` / `LF_PORT` | `127.0.0.1` / `8080` | Host address and port the app is published on |
| `LF_IMAGE` | Docker Hub `1.0.0` | Image to run |

Further frontend options (public access level, languages, mail, LDAP, …) are in [`config/myconfig.lua`](src/liquid_feedback_frontend-v4.0.0/config/myconfig.lua).

---

## Engineering notes

**Multi-stage build.** The first stage compiles LiquidFeedback Core (C, against libpq), Moonbridge (C, with bmake) and WebMCP (C + Lua) with the full toolchain. The runtime stage is `debian:bookworm-slim` with only the shared libraries they need. Every binary and Lua module is checked with `ldd` for missing libraries.

**Security hardening**
- The app runs as the unprivileged `www-data` user.
- PostgreSQL is not published to the host; only the app container reaches it over the Compose network.
- The app is bound to `127.0.0.1` by default and is meant to sit behind an HTTPS reverse proxy.
- No credentials in the image or repository: the configuration reads them from environment variables.
- `.dockerignore` keeps the database directory and `.env` out of the build context.

**Problems found and fixed along the way**
- **"Cookie error" on every page over plain HTTP.** The frontend sets its session cookie with `SameSite=None`, and WebMCP only adds `Secure` for `https://` base URLs. Current browsers reject `SameSite=None` without `Secure`, so the session cookie was dropped and never matched its `SameSite=Lax` twin. Fixed by falling back to `Lax` on plain HTTP; behaviour over HTTPS is unchanged.
- **Unstyled pages / HTTP 500 on `style.css`.** The 4.x frontend compiles its Material Design theme with `sassc` at runtime. That dependency is missing from the upstream install guide, so it was added to the image.
- **Stack traces and SQL shown to visitors.** The default error page printed the full Lua stack trace and the request's SQL trace, including a session secret. The error page now shows a generic message, and the details are written to `docker compose logs app`.
- **Race between update jobs.** Running the initial `lf_update` alongside the update loop caused PostgreSQL serialization failures, so the first run now completes before the loop starts.
- **Windows line endings.** `.gitattributes` forces LF for shell scripts and Dockerfiles, and the build also strips CR characters from the entrypoint, so a Windows checkout still produces a working image.

### Changes to upstream source

| File | Change |
|---|---|
| `src/liquid_feedback_frontend-v4.0.0/model/session.lua` | `SameSite=Lax` session cookie when not served over HTTPS |
| `src/liquid_feedback_frontend-v4.0.0/app/main/_layout/system_error.html` | Error details and trace removed from the public error page |
| `src/liquid_feedback_frontend-v4.0.0/config/myconfig.lua` | Settings read from environment variables; errors logged to stderr |

Everything else is the unmodified upstream release.

---

## Operations

```bash
docker compose ps                     # status and health checks
docker compose logs -f app            # frontend + lf_update output, system errors
docker compose exec postgres psql -U lf liquid_feedback
docker compose exec postgres pg_dump -U lf liquid_feedback > backup.sql   # backup
docker compose pull && docker compose up -d                              # update
```

For production you also need:
- an HTTPS reverse proxy in front of port 8080,
- a mail relay, because LiquidFeedback sends invitations and notifications by email,
- regular database backups.

---

## Releases

Pushing a Git tag such as `v1.0.1` makes the [GitHub Actions workflow](.github/workflows/docker-publish.yml) build the image and publish it to Docker Hub as `1.0.1` and `latest`. Pull requests and pushes to `main` are built as a check without publishing.

---

## License

The Docker packaging in this repository is MIT-licensed, see [LICENSE](LICENSE).
LiquidFeedback, WebMCP and Moonbridge are MIT-licensed by Public Software Group e. V., Berlin; their licence files are included with their source.
