FROM docker.io/library/node:24.18.0-bookworm-slim@sha256:6f7b03f7c2c8e2e784dcf9295400527b9b1270fd37b7e9a7285cf83b6951452d AS build
WORKDIR /app

COPY package.json package-lock.json .npmrc .nvmrc ./
RUN test "$(node --version)" = "v$(cat .nvmrc)" \
    && test "$(npm --version)" = "$(node -p 'require("./package.json").devEngines.packageManager.version')" \
    && npm ci --include=dev

COPY index.html tsconfig.json vite.config.ts vitest.config.ts ./
COPY src/ ./src/
RUN npm run build

FROM ghcr.io/nginx/nginx-unprivileged:1.30.9-alpine-slim@sha256:169b069632fc542f6cee7a4bc7df2c50c27364faa26df14a0fbff44ea2092607 AS runtime
USER root
RUN apk add --no-cache busybox=1.37.0-r32 busybox-binsh=1.37.0-r32 ssl_client=1.37.0-r32

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY routing-compose.conf routing-azure.conf /etc/nginx/opsforge/
COPY --chmod=0755 40-opsforge-routing.sh /docker-entrypoint.d/
COPY --from=build /app/dist/ /srv/opsforge/

USER 101
EXPOSE 8080
