#!/bin/sh
set -eu
export LC_ALL=C

: "${OPSFORGE_SQL_SA_PASSWORD:?Set OPSFORGE_SQL_SA_PASSWORD in .env}"
: "${OPSFORGE_SQL_APP_PASSWORD:?Set OPSFORGE_SQL_APP_PASSWORD in .env}"

# Keep the app password safe for both a SQL string literal and a connection string.
case "$OPSFORGE_SQL_APP_PASSWORD" in
    *[!A-Za-z0-9_-]*)
        echo 'The app password may contain only ASCII letters, digits, underscores and hyphens.' >&2
        exit 1
        ;;
esac
if [ "${#OPSFORGE_SQL_APP_PASSWORD}" -lt 16 ] || [ "${#OPSFORGE_SQL_APP_PASSWORD}" -gt 128 ]; then
    echo 'The app password must contain 16 to 128 characters.' >&2
    exit 1
fi
if [ "$OPSFORGE_SQL_SA_PASSWORD" = "$OPSFORGE_SQL_APP_PASSWORD" ]; then
    echo 'Choose different SQL administrator and application passwords.' >&2
    exit 1
fi

sqlcmd=/opt/mssql-tools18/bin/sqlcmd
run_as_sa() {
    SQLCMDPASSWORD="$OPSFORGE_SQL_SA_PASSWORD" "$sqlcmd" -S tcp:sql,1433 -U sa -C -b -l 5 -x "$@"
}

echo 'Ensuring the OpsForgeCompose database exists.'
run_as_sa -d master -Q "IF DB_ID(N'OpsForgeCompose') IS NULL EXEC(N'CREATE DATABASE [OpsForgeCompose]');"

echo 'Applying pending OpsForge EF Core migrations.'
run_as_sa -d OpsForgeCompose -i /opt/opsforge/migrations.sql

echo 'Ensuring the incident application login and permissions exist.'
# Keep SQL diagnostics from this credential-bearing batch out of container logs.
if ! run_as_sa -d master >/dev/null 2>&1 <<SQL
IF SUSER_ID(N'opsforge_app') IS NULL
    CREATE LOGIN [opsforge_app] WITH PASSWORD = '$OPSFORGE_SQL_APP_PASSWORD', CHECK_POLICY = ON, CHECK_EXPIRATION = OFF;
GO
USE [OpsForgeCompose];
GO
IF DATABASE_PRINCIPAL_ID(N'opsforge_app') IS NULL
    CREATE USER [opsforge_app] FOR LOGIN [opsforge_app] WITH DEFAULT_SCHEMA = [dbo];
GO
GRANT SELECT, INSERT, UPDATE, DELETE ON OBJECT::[dbo].[Incidents] TO [opsforge_app];
GO
SQL
then
    echo 'Application login or permission setup failed. Check the password policy and the existing database user mapping.' >&2
    exit 1
fi

if ! SQLCMDPASSWORD="$OPSFORGE_SQL_APP_PASSWORD" "$sqlcmd" -S tcp:sql,1433 -d OpsForgeCompose \
    -U opsforge_app -C -b -l 5 -Q 'SELECT TOP (0) [Id] FROM [dbo].[Incidents];' >/dev/null 2>&1; then
    echo 'Application login verification failed. Check that .env matches the credentials of this volume.' >&2
    exit 1
fi
echo 'OpsForgeCompose migrations and application login verification succeeded.'
