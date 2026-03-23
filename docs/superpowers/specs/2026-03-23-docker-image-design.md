# Docker Image Design — proof-sdk

Date: 2026-03-23

## Overview

A two-stage Alpine Linux Docker image that builds and serves the proof-sdk application. The builder stage compiles all artifacts; the runtime stage contains only what is needed to run.

Base image registry: `zot.tail48c2e7.ts.net` (pull-through proxy for Docker Hub).

---

## Prerequisites

`package-lock.json` is currently listed in `.gitignore`. Docker builds require a deterministic install. Before building the image, remove `package-lock.json` from `.gitignore` and commit it. Until then, the Dockerfile uses `npm install` instead of `npm ci` — which works but is non-reproducible.

The Dockerfile will use `npm install` as the install command. Once the lockfile is committed, it can be changed to `npm ci` with no other changes.

---

## Stage 1: builder

**Base:** `zot.tail48c2e7.ts.net/proxy-dockerio/library/node:22-alpine`

**WORKDIR:** `/app`

**Purpose:** Compile frontend, compile server TypeScript, and prune devDependencies to leave a prod-only `node_modules` with native modules compiled for the target platform.

### Build tools

Install via apk (needed for native module compilation):

```
python3 make g++
```

Required by:
- `better-sqlite3` — native SQLite binding
- `@resvg/resvg-js` — native SVG renderer (falls back to WASM on some platforms, but build tools ensure the native path)

### Steps

1. Copy `package.json` (and `package-lock.json` once committed), `packages/`, `apps/` first — these change infrequently, maximising Docker layer cache.
2. `npm install` (or `npm ci` once lockfile is committed) — full install including devDependencies.
3. Copy remaining source (`.`, respecting `.dockerignore`).
4. `npm run build` — Vite compiles frontend to `dist/`; `finalize-web-build.mjs` writes `dist/web-artifact-manifest.json`. Accepts build args `GIT_COMMIT_SHA` (defaults to `uncommitted`) and `BUILD_RELEASE_DATE` (defaults to build-time ISO timestamp).
5. `npx esbuild server/index.ts --bundle --platform=node --format=esm --packages=external --outfile=dist-server/server/index.js` — bundles the server entry point to `dist-server/server/index.js`. `tsc` cannot be used here because `server/` files import from `src/` which uses extensionless Vite-style relative imports incompatible with `tsc --moduleResolution NodeNext`. esbuild resolves all local imports at bundle time while keeping `node_modules` external so native addons (`better-sqlite3`, `@resvg/resvg-js`) load from `node_modules` at runtime.
6. Copy `public/` into `dist-server/public/` — the server resolves static assets via `path.join(__dirname, '..', 'public')`, where `__dirname` at runtime is `/app/dist-server/server`, so the resolved path is `/app/dist-server/public`.
7. `npm prune --omit=dev` — removes devDependencies in-place without re-downloading or recompiling native modules (preferred over `npm ci --omit=dev` which would delete and reinstall `node_modules`).

---

## Stage 2: runtime

**Base:** `zot.tail48c2e7.ts.net/proxy-dockerio/library/node:22-alpine`

**WORKDIR:** `/app`

**Purpose:** Minimal runtime image. No build tools, no devDependencies.

### Additions

- `tini` — lightweight init for PID 1; ensures Node receives SIGTERM correctly and zombie processes are reaped.

### Artifacts copied from builder

| Source | Destination | Purpose |
|---|---|---|
| `/app/node_modules` | `/app/node_modules` | Production deps + compiled native modules |
| `/app/dist` | `/app/dist` | Vite frontend bundle |
| `/app/dist-server` | `/app/dist-server` | Compiled server JS + `public/` static assets |
| `/app/package.json` | `/app/package.json` | Workspace module resolution |

Note: `public/` is nested inside `dist-server/` (see step 6 above), so it is included in the `dist-server` copy automatically.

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
| `BUILD_RELEASE_DATE` | _(build-time ISO timestamp)_ | Embedded in `dist/web-artifact-manifest.json` |

---

## Notes

- **`.proof-build-info.json`:** `server/build-info.ts` attempts to read `dist-server/.proof-build-info.json` at startup. The server handles its absence gracefully (catches the error and returns defaults), so no action is required. The `/health` endpoint will return `buildInfo: {}` if the file is absent.
- **`.dockerignore`:** The existing file already excludes `node_modules`, `dist`, `dist-server`, `*.db`, `.git`, and `docs/*` (with `docs/agent-docs.md` allowed). No changes needed.

---

## Expected image size

~150–250 MB for the runtime stage. The builder stage is discarded.

---

## Not in scope

- Pushing the image to the Zot registry (future work).
- Woodpecker CI pipeline integration (separate task).
- Multi-platform builds (`linux/arm64`).
