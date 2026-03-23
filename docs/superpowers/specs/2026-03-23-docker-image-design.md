# Docker Image Design — proof-sdk

Date: 2026-03-23

## Overview

A two-stage Alpine Linux Docker image that builds and serves the proof-sdk application. The builder stage compiles all artifacts; the runtime stage contains only what is needed to run.

Base image registry: `zot.tail48c2e7.ts.net` (pull-through proxy for Docker Hub).

---

## Stage 1: builder

**Base:** `zot.tail48c2e7.ts.net/docker.io/library/node:22-alpine`

**Purpose:** Compile frontend, compile server TypeScript, and produce a prod-only `node_modules` with native modules compiled for the target platform.

### Build tools

Install via apk (needed for native module compilation):

```
python3 make g++
```

Required by:
- `better-sqlite3` — native SQLite binding
- `@resvg/resvg-js` — native SVG renderer (falls back to WASM on some platforms, but build tools ensure the native path)

### Steps

1. Copy `package.json`, `package-lock.json`, `packages/`, `apps/` first — these change infrequently, maximising Docker layer cache.
2. `npm ci` — full install including devDependencies.
3. Copy remaining source (`.`, respecting `.dockerignore`).
4. `npm run build` — Vite compiles frontend to `dist/`; `finalize-web-build.mjs` writes `dist/web-artifact-manifest.json`. Accepts build arg `GIT_COMMIT_SHA` (defaults to `uncommitted`).
5. `npx tsc -p tsconfig.server.json` — compiles `server/**/*` to `dist-server/` (entry: `dist-server/server/index.js`).
6. `npm ci --omit=dev` — removes devDependencies in-place, leaving only production deps with compiled native modules.

---

## Stage 2: runtime

**Base:** `zot.tail48c2e7.ts.net/docker.io/library/node:22-alpine`

**Purpose:** Minimal runtime image. No build tools, no devDependencies.

### Additions

- `tini` — lightweight init for PID 1; ensures Node receives SIGTERM correctly and zombie processes are reaped.

### Artifacts copied from builder

| Source | Destination | Purpose |
|---|---|---|
| `/app/node_modules` | `/app/node_modules` | Production deps + compiled native modules |
| `/app/dist` | `/app/dist` | Vite frontend bundle |
| `/app/dist-server` | `/app/dist-server` | Compiled server JS |
| `/app/public` | `/app/public` | Static assets served by Express |
| `/app/package.json` | `/app/package.json` | Workspace module resolution |

### Environment

| Variable | Default | Purpose |
|---|---|---|
| `PORT` | `4000` | HTTP listen port |
| `DATABASE_PATH` | `/data/proof-share.db` | SQLite database file path |
| `PROOF_CORS_ALLOW_ORIGINS` | _(unset — uses server defaults)_ | Comma-separated CORS origins |

### Persistence

`VOLUME /data` declared in the image. Mount a host path or named volume here to persist the SQLite database across container restarts:

```
docker run -v /path/on/host:/data proof-sdk
```

### Port

`EXPOSE 4000`

### Entrypoint

```
ENTRYPOINT ["tini", "--"]
CMD ["node", "dist-server/server/index.js"]
```

---

## Build args

| Arg | Default | Purpose |
|---|---|---|
| `GIT_COMMIT_SHA` | `uncommitted` | Embedded in `dist/web-artifact-manifest.json` |

---

## .dockerignore

The existing `.dockerignore` already excludes `node_modules`, `dist`, `dist-server`, `*.db`, `.git`, and `docs/*` (with `docs/agent-docs.md` allowed). No changes needed.

---

## Expected image size

~150–250 MB for the runtime stage. The builder stage is discarded.

---

## Not in scope

- Pushing the image to the Zot registry (future work).
- Woodpecker CI pipeline integration (separate task).
- Multi-platform builds (`linux/arm64`).
