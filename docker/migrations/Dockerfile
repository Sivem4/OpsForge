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

FROM scratch AS client-packages
ADD --checksum=sha256:c739ba71614ca757ff8946d1c5723725c326720906b410daee155ce79fa816fa \
    https://packages.microsoft.com/ubuntu/24.04/prod/pool/main/m/msodbcsql18/msodbcsql18_18.7.2.1-1_amd64.deb /msodbcsql18.deb
ADD --checksum=sha256:d7c3496c1ff3fd38a455c44ae966b2938acc91d082e12bed809b07960687cedb \
    https://packages.microsoft.com/ubuntu/24.04/prod/pool/main/m/mssql-tools18/mssql-tools18_18.7.1.1-1_amd64.deb /mssql-tools18.deb

FROM docker.io/library/ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS runtime
# The minimal Ubuntu base needs a CA bundle to reach the HTTPS snapshot.
RUN --mount=type=bind,from=build,source=/etc/ssl/certs/ca-certificates.crt,target=/tmp/bootstrap-ca.crt \
    --mount=type=bind,from=client-packages,target=/tmp/client-packages \
    apt-get -o Acquire::https::CaInfo=/tmp/bootstrap-ca.crt update --error-on=any --snapshot 20261210T000000Z \
    && ACCEPT_EULA=Y DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::https::CaInfo=/tmp/bootstrap-ca.crt \
       install -y --no-install-recommends --snapshot 20261210T000000Z \
       libc6=2.39-0ubuntu8.13 libc-bin=2.39-0ubuntu8.13 ca-certificates libgssapi-krb5-2 \
       /tmp/client-packages/msodbcsql18.deb /tmp/client-packages/mssql-tools18.deb \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --gid 0 --no-create-home --no-log-init --shell /usr/sbin/nologin mssql

USER mssql
RUN /opt/mssql-tools18/bin/sqlcmd -? > /dev/null
COPY --from=build /out/migrations.sql /opt/opsforge/migrations.sql
COPY docker/migrations/init.sh /opt/opsforge/init.sh
ENTRYPOINT ["/bin/sh", "/opt/opsforge/init.sh"]
