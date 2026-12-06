FROM mcr.microsoft.com/dotnet/sdk:10.0.400-noble@sha256:4beef5b8919dcaa2dc924233bd069257e883cc7a061e09088a97d152d6a48510 AS build
WORKDIR /src

COPY global.json NuGet.Config ./
COPY .config/dotnet-tools.json ./.config/
COPY src/OpsForge.Api/OpsForge.Api.csproj src/OpsForge.Api/packages.lock.json ./src/OpsForge.Api/
RUN dotnet restore src/OpsForge.Api/OpsForge.Api.csproj \
    --configfile NuGet.Config \
    --locked-mode \
    -p:Configuration=Release \
    -p:SelfContained=false \
    -p:UseAppHost=false
RUN dotnet tool restore --configfile NuGet.Config

COPY src/OpsForge.Api/ ./src/OpsForge.Api/
RUN dotnet build src/OpsForge.Api/OpsForge.Api.csproj \
    --configuration Release \
    --no-restore \
    -p:SelfContained=false \
    -p:UseAppHost=false \
    && mkdir -p /out \
    && ConnectionStrings__OpsForge='Server=localhost;Database=OpsForgeCompose;Integrated Security=true' \
       dotnet ef migrations script --idempotent \
       --project src/OpsForge.Api/OpsForge.Api.csproj \
       --startup-project src/OpsForge.Api/OpsForge.Api.csproj \
       --configuration Release --no-build --output /out/migrations.sql

FROM mcr.microsoft.com/mssql/server:2022-CU27-GDR2-ubuntu-22.04@sha256:11927f5edc5122658e90b3a80ee36e8aef779310bf771415c1d89271859c73fd
RUN test -x /opt/mssql-tools18/bin/sqlcmd
COPY --from=build /out/migrations.sql /opt/opsforge/migrations.sql
COPY docker/migrations/init.sh /opt/opsforge/init.sh
ENTRYPOINT ["/bin/sh", "/opt/opsforge/init.sh"]
