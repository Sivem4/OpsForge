FROM mcr.microsoft.com/dotnet/sdk:10.0.400-noble@sha256:4beef5b8919dcaa2dc924233bd069257e883cc7a061e09088a97d152d6a48510 AS build
WORKDIR /src

COPY global.json NuGet.Config ./
COPY src/OpsForge.Api/OpsForge.Api.csproj src/OpsForge.Api/packages.lock.json ./src/OpsForge.Api/
RUN dotnet restore src/OpsForge.Api/OpsForge.Api.csproj \
    --configfile NuGet.Config \
    --locked-mode \
    -p:Configuration=Release \
    -p:SelfContained=false \
    -p:UseAppHost=false

COPY src/OpsForge.Api/ ./src/OpsForge.Api/
ARG OPSFORGE_COMMIT_SHA
ARG OPSFORGE_BUILD_TIMESTAMP_UTC
RUN dotnet publish src/OpsForge.Api/OpsForge.Api.csproj \
    --configuration Release \
    --no-restore \
    --output /app/publish \
    -p:SelfContained=false \
    -p:UseAppHost=false \
    -p:OpsForgeCommitSha="$OPSFORGE_COMMIT_SHA" \
    -p:OpsForgeBuildTimestampUtc="$OPSFORGE_BUILD_TIMESTAMP_UTC"

FROM mcr.microsoft.com/dotnet/aspnet:10.0.16-noble@sha256:e4f02c02f087efd118ac2d279306df7ef2c686945dd9e42e53a5666564830cd7 AS runtime
RUN apt-get update --error-on=any --snapshot 20261210T000000Z \
    && apt-get install -y --no-install-recommends --snapshot 20261210T000000Z \
       libc6=2.39-0ubuntu8.13 libc-bin=2.39-0ubuntu8.13 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

ENV ASPNETCORE_ENVIRONMENT=Production \
    ASPNETCORE_HTTP_PORTS=8080

EXPOSE 8080
COPY --from=build /app/publish/ ./
USER $APP_UID
ENTRYPOINT ["dotnet", "OpsForge.Api.dll"]
