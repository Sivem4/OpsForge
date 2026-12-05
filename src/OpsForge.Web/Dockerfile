FROM docker.io/library/node:24.18.0-bookworm-slim@sha256:6f7b03f7c2c8e2e784dcf9295400527b9b1270fd37b7e9a7285cf83b6951452d AS build
WORKDIR /app

COPY package.json package-lock.json .npmrc .nvmrc ./
RUN test "$(node --version)" = "v$(cat .nvmrc)" \
    && test "$(npm --version)" = "$(node -p 'require("./package.json").devEngines.packageManager.version')" \
    && npm ci --include=dev

COPY index.html tsconfig.json vite.config.ts vitest.config.ts ./
COPY src/ ./src/
RUN npm run build

FROM ghcr.io/nginx/nginx-unprivileged:1.30.8-alpine-slim@sha256:bb9e3d088ffe714630d4b7bc8f76dd27dd905b24c4436819069555db5fd81e00 AS runtime

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist/ /srv/opsforge/

USER 101
EXPOSE 8080
