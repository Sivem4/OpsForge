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

FROM mcr.microsoft.com/dotnet/aspnet:10.0.15-noble@sha256:446dbac5f41166b69462c29c109999b5bfc893993c4fe112cfe4a25e953272c5 AS runtime
WORKDIR /app

ENV ASPNETCORE_ENVIRONMENT=Production \
    ASPNETCORE_HTTP_PORTS=8080

EXPOSE 8080
COPY --from=build /app/publish/ ./
USER $APP_UID
ENTRYPOINT ["dotnet", "OpsForge.Api.dll"]
