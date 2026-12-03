# API image for Cloud Run. Node runs the TypeScript sources directly (--experimental-transform-types:
# the sources use parameter properties, which plain type stripping rejects),
# so there is no build step. Build from the repo root: docker build -t takt-api .
FROM node:24-slim
WORKDIR /app
RUN corepack enable
COPY pnpm-lock.yaml pnpm-workspace.yaml package.json ./
COPY apps/api/package.json apps/api/
COPY packages/contract/package.json packages/contract/
COPY packages/core/package.json packages/core/
COPY packages/fixtures/package.json packages/fixtures/
RUN pnpm install --frozen-lockfile --prod --filter @takt/api...
COPY tsconfig.base.json ./
COPY apps/api/src apps/api/src
COPY packages packages
ENV NODE_ENV=production HOST=0.0.0.0 PORT=8080
USER node
CMD ["node", "--experimental-transform-types", "--disable-warning=ExperimentalWarning", "apps/api/src/main.ts"]
