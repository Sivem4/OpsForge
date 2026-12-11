FROM mcr.microsoft.com/dotnet/sdk:10.0.405-noble@sha256:aff8e56307cc2389d1b07d60a2d9512402361d445be6e24630e1edf89ae50bcd AS sdk

FROM sdk AS build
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

FROM sdk AS ubuntu-packages
COPY docker/migrations/ubuntu-packages.lock docker/migrations/fetch-ubuntu-packages.sh /tmp/
RUN /bin/sh /tmp/fetch-ubuntu-packages.sh /tmp/ubuntu-packages.lock /packages

FROM scratch AS client-packages
ADD --checksum=sha256:c739ba71614ca757ff8946d1c5723725c326720906b410daee155ce79fa816fa \
    https://packages.microsoft.com/ubuntu/24.04/prod/pool/main/m/msodbcsql18/msodbcsql18_18.7.2.1-1_amd64.deb /msodbcsql18.deb
ADD --checksum=sha256:d7c3496c1ff3fd38a455c44ae966b2938acc91d082e12bed809b07960687cedb \
    https://packages.microsoft.com/ubuntu/24.04/prod/pool/main/m/mssql-tools18/mssql-tools18_18.7.1.1-1_amd64.deb /mssql-tools18.deb

FROM docker.io/library/ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS runtime
# Mount installers only for the offline APT transaction.
RUN --network=none \
    --mount=type=bind,from=ubuntu-packages,source=/packages,target=/tmp/ubuntu-packages \
    --mount=type=bind,from=client-packages,target=/tmp/client-packages \
    mkdir -p /tmp/apt-sources/parts \
    && : > /tmp/apt-sources/sources.list \
    && ACCEPT_EULA=Y DEBIAN_FRONTEND=noninteractive apt-get \
       -o Dir::Etc::sourcelist=/tmp/apt-sources/sources.list \
       -o Dir::Etc::sourceparts=/tmp/apt-sources/parts \
       install -y --no-install-recommends \
       /tmp/ubuntu-packages/*.deb /tmp/client-packages/*.deb \
    && rm -rf /tmp/apt-sources /var/lib/apt/lists/* \
    && useradd --uid 10001 --gid 0 --no-create-home --no-log-init --shell /usr/sbin/nologin mssql

USER mssql
RUN /opt/mssql-tools18/bin/sqlcmd -? > /dev/null
COPY --from=build /out/migrations.sql /opt/opsforge/migrations.sql
COPY docker/migrations/init.sh /opt/opsforge/init.sh
ENTRYPOINT ["/bin/sh", "/opt/opsforge/init.sh"]
