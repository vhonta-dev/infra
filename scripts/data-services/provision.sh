#!/usr/bin/env bash
# Run from the trusted IAP administration path against the reviewed private DB.
set +x
set -euo pipefail
umask 077
: "${GCP_PROJECT_ID:?}" "${PGHOST:?}" "${PGSSLROOTCERT:?}"
export PGUSER=postgres PGSSLMODE=verify-ca PGCONNECT_TIMEOUT=10
root=$(cd "$(dirname "$0")/../.." && pwd)
app=${1:?Provide an enrolled application name}
config=$(jq -er --arg app "$app" '.[$app] // error("Unknown application")' "$root/terraform/enrollment/data-services.json")
[[ "$app" =~ ^[a-z][a-z0-9_]{0,30}$ ]]
database=$(jq -er '.database' <<<"$config")
[[ "$database" =~ ^[a-z][a-z0-9_]{0,30}$ ]]
export PGPASSWORD
PGPASSWORD=$(gcloud secrets versions access latest --secret=shared-postgresql-admin-password --project="$GCP_PROJECT_ID")
trap 'unset PGPASSWORD DB_ROLE_PASSWORD' EXIT
psql_admin() {
  psql -X -w -v ON_ERROR_STOP=1 "$@"
}

# PostgreSQL roles are instance-wide. Remove PUBLIC's login path to the
# administrative databases and all enrolled application DBs before enrollment.
psql_admin -d postgres -v database="$database" <<'SQL'
REVOKE CONNECT, TEMPORARY ON DATABASE postgres, template1 FROM PUBLIC;
SQL
while IFS= read -r enrolled_database; do
  psql_admin -d postgres -v database="$enrolled_database" <<'SQL'
REVOKE ALL ON DATABASE :"database" FROM PUBLIC;
SQL
done < <(jq -er '.[].database' "$root/terraform/enrollment/data-services.json")

for role in runtime migration backup; do
  name="${app}_${role}"
  secret="${app}-${role}-db-password"
  limit=$(jq -er --arg role "$role" '.connections[$role] | select(type == "number" and . > 0 and . == floor)' <<<"$config")
  # List first: an authorization or network error must stop instead of being
  # misinterpreted as a missing credential. No secret payload enters argv.
  versions=$(gcloud secrets versions list "$secret" --project="$GCP_PROJECT_ID" --filter='state=ENABLED' --format='value(name)' --limit=1)
  if [[ -z "$versions" ]]; then
    openssl rand -hex 32 | tr -d '\n' | gcloud secrets versions add "$secret" --project="$GCP_PROJECT_ID" --data-file=- >/dev/null
  fi
  export DB_ROLE_PASSWORD
  DB_ROLE_PASSWORD=$(gcloud secrets versions access latest --secret="$secret" --project="$GCP_PROJECT_ID")
  # Send a SCRAM verifier instead of the plaintext to PostgreSQL. The verifier
  # is also sensitive and is never logged by this procedure.
  SCRAM_VERIFIER=$(python3 - <<'PY'
import base64, hashlib, hmac, os
password = os.environ['DB_ROLE_PASSWORD'].encode()
salt = os.urandom(16)
iterations = 4096
salted = hashlib.pbkdf2_hmac('sha256', password, salt, iterations)
client = hmac.new(salted, b'Client Key', 'sha256').digest()
stored = hashlib.sha256(client).digest()
server = hmac.new(salted, b'Server Key', 'sha256').digest()
enc = lambda value: base64.b64encode(value).decode()
print(f'SCRAM-SHA-256${iterations}:{enc(salt)}${enc(stored)}:{enc(server)}')
PY
)
  export SCRAM_VERIFIER
  unset DB_ROLE_PASSWORD
  psql_admin -d postgres -v role="$name" -v limit="$limit" -v database="$database" <<'SQL'
BEGIN;
SELECT pg_advisory_xact_lock(hashtext(:'role'));
SELECT format('CREATE ROLE %I NOLOGIN', :'role')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role') \gexec
-- Fail if an existing role has unexpected memberships rather than silently
-- inheriting privileges from a role outside this procedure's ownership.
SELECT NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls)
  AND NOT EXISTS (SELECT FROM pg_auth_members m WHERE m.member = pg_roles.oid) AS isolated
FROM pg_roles WHERE rolname = :'role' \gset
\if :isolated
\else
  SELECT 1 / 0;
\endif
\getenv verifier SCRAM_VERIFIER
ALTER ROLE :"role" LOGIN NOCREATEDB NOCREATEROLE NOINHERIT CONNECTION LIMIT :limit PASSWORD :'verifier';
REVOKE ALL ON DATABASE :"database" FROM :"role";
GRANT CONNECT ON DATABASE :"database" TO :"role";
COMMIT;
SQL
  unset SCRAM_VERIFIER
done

psql_admin -d "$database" -v database="$database" -v migration="${app}_migration" -v runtime="${app}_runtime" -v backup="${app}_backup" <<'SQL'
BEGIN;
SELECT pg_advisory_xact_lock(hashtext(current_database()));
REVOKE ALL ON SCHEMA public FROM PUBLIC;
-- Migrations exclusively own the application schema. The admin retains
-- membership in the migration role for provisioning and recovery.
GRANT :"migration" TO CURRENT_USER WITH SET TRUE;
GRANT CREATE ON DATABASE :"database" TO :"migration";
ALTER SCHEMA public OWNER TO :"migration";
REVOKE CREATE ON DATABASE :"database" FROM :"migration";
SET LOCAL ROLE :"migration";
REVOKE ALL ON SCHEMA public FROM :"runtime", :"backup";
GRANT USAGE ON SCHEMA public TO :"runtime", :"backup";
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, :"runtime", :"backup";
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, :"runtime", :"backup";
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO :"runtime";
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO :"runtime";
GRANT SELECT ON ALL TABLES IN SCHEMA public TO :"backup";
GRANT SELECT ON ALL SEQUENCES IN SCHEMA public TO :"backup";
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"runtime";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO :"runtime";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO :"backup";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON SEQUENCES TO :"backup";
COMMIT;
SQL
printf 'Provisioned roles and schema grants for the enrolled database.\n'
