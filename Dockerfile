# syntax=docker/dockerfile:1

# ── Stage 1: builder ──────────────────────────────────────────────────────────
FROM zot.tail48c2e7.ts.net/proxy-dockerio/library/node:22-alpine AS builder

WORKDIR /app

# Build tools required by native modules (better-sqlite3, @resvg/resvg-js)
RUN apk add --no-cache python3 make g++

# Copy dependency manifests and workspace packages first — maximise layer cache.
# These change less often than application source.
COPY package.json package-lock.json ./
COPY packages/ ./packages/
COPY apps/ ./apps/

# Full install including devDependencies (lockfile pins exact versions)
RUN npm ci

# Copy remaining source (respects .dockerignore)
COPY . .

# Build args for web artifact manifest (finalize-web-build.mjs reads from env)
ARG GIT_COMMIT_SHA=uncommitted
ARG BUILD_RELEASE_DATE
ENV GIT_COMMIT_SHA=$GIT_COMMIT_SHA
ENV BUILD_RELEASE_DATE=$BUILD_RELEASE_DATE

# Compile Vite frontend → dist/  and write dist/web-artifact-manifest.json
RUN npm run build

# Compile server TypeScript → dist-server/ via esbuild.
# tsc is not used here because server files import from src/ which uses
# Vite-style bare relative imports incompatible with Node ESM output.
# esbuild bundles everything into individual CJS-compatible JS files and
# rewrites all imports at compile time, bypassing the extension issue.
# --platform=node ensures native Node.js module semantics.
# --packages=external keeps node_modules out of the bundle so native addons
# (better-sqlite3, @resvg/resvg-js) load from node_modules at runtime.
RUN npx esbuild server/index.ts \
      --bundle \
      --platform=node \
      --format=esm \
      --packages=external \
      --outfile=dist-server/server/index.js

# Copy public/ into dist-server/public/
# The server resolves: path.join(__dirname, '..', 'public')
# where __dirname = /app/dist-server/server → resolves to /app/dist-server/public
RUN cp -r public/ dist-server/public/

# Remove devDependencies in-place — preserves compiled native modules
# (preferred over npm ci --omit=dev which would delete and reinstall node_modules)
RUN npm prune --omit=dev


# ── Stage 2: runtime ─────────────────────────────────────────────────────────
FROM zot.tail48c2e7.ts.net/proxy-dockerio/library/node:22-alpine

WORKDIR /app

# tini: lightweight init for PID 1; forwards SIGTERM to Node, reaps zombies
RUN apk add --no-cache tini

# Production artifacts from builder
COPY --from=builder /app/node_modules ./node_modules
COPY --from=builder /app/dist         ./dist
COPY --from=builder /app/dist-server  ./dist-server
COPY --from=builder /app/package.json ./package.json

# Runtime environment
ENV PORT=4000
ENV DATABASE_PATH=/data/proof-share.db
# PROOF_CORS_ALLOW_ORIGINS is intentionally unset — server uses its own defaults

# Persist the SQLite database across container restarts
VOLUME /data

EXPOSE 4000

ENTRYPOINT ["tini", "--"]
CMD ["node", "dist-server/server/index.js"]
