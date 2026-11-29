[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$password = $env:PG_EXPORTER_PASSWORD
if ($password -cnotmatch '^[A-Za-z0-9_]{32,128}$') {
    throw 'Set PG_EXPORTER_PASSWORD to 32–128 random ASCII letters, digits or underscores.'
}
$container = 'radkov-docker-practice-db-1'
$project = docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' $container
if ($project -ne 'radkov-docker-practice') { throw 'Unexpected database container.' }

$sql = @"
BEGIN;
SELECT 'CREATE ROLE exporter LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'exporter') \gexec
ALTER ROLE exporter LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '$password';
GRANT CONNECT ON DATABASE appdb TO exporter;
GRANT pg_read_all_stats TO exporter;
COMMIT;
"@
# SQL goes over stdin. Suppress SQL diagnostics to keep credentials out of output.
$command = 'exec psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
try { $sql | docker exec -i $container sh -c $command 2>$null | Out-Null }
catch { throw 'Could not configure the PostgreSQL exporter role.' }

$check = @"
SELECT rolname, rolcanlogin, rolsuper, rolcreatedb, rolcreaterole, rolreplication,
       rolbypassrls, has_database_privilege(rolname, 'appdb', 'CONNECT') AS db_connect,
       pg_has_role(rolname, 'pg_read_all_stats', 'MEMBER') AS read_stats,
       has_table_privilege(rolname, 'public.items', 'SELECT') AS items_select,
       has_table_privilege(rolname, 'public.items', 'INSERT, UPDATE, DELETE, TRUNCATE') AS items_write
FROM pg_roles WHERE rolname = 'exporter';
"@
$check | docker exec -i $container sh -c $command
