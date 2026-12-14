#!/bin/sh
# LiquidFeedback container entrypoint
#  1. waits for PostgreSQL
#  2. loads core.sql on first start, seeds base settings and an admin invite
#  3. runs lf_update* in a background loop
#  4. runs the Moonbridge/WebMCP frontend in the foreground
set -eu

# libpq (psql, lf_update) reads these variables directly
: "${PGHOST:=postgres}"
: "${PGPORT:=5432}"
: "${PGUSER:=lf}"
: "${PGDATABASE:=liquid_feedback}"
export PGHOST PGPORT PGUSER PGDATABASE PGPASSWORD

LF_CORE=/opt/liquid_feedback_core
LF_UPDATE_INTERVAL="${LF_UPDATE_INTERVAL:-5}"

log() { echo "[entrypoint] $*"; }

log "waiting for PostgreSQL at ${PGHOST}:${PGPORT} ..."
i=0
until pg_isready -q; do
  i=$((i + 1))
  if [ "$i" -ge 60 ]; then
    log "PostgreSQL not reachable after 120s, giving up"; exit 1
  fi
  sleep 2
done

psql_q() { psql -v ON_ERROR_STOP=1 -qtA "$@"; }

if [ "$(psql_q -c "SELECT to_regclass('public.system_setting') IS NOT NULL")" != "t" ]; then
  log "empty database: loading core.sql"
  psql_q -f "$LF_CORE/core.sql" >/dev/null
fi

if [ "$(psql_q -c 'SELECT count(*) FROM system_setting')" = "0" ]; then
  log "seeding system_setting and contingent"
  psql_q <<'SQL'
INSERT INTO system_setting (member_ttl) VALUES ('1 year');
INSERT INTO contingent (polling, time_frame, text_entry_limit, initiative_limit) VALUES (false, '1 hour', 20, 6);
INSERT INTO contingent (polling, time_frame, text_entry_limit, initiative_limit) VALUES (false, '1 day', 80, 12);
INSERT INTO contingent (polling, time_frame, text_entry_limit, initiative_limit) VALUES (true, '1 hour', 200, 60);
INSERT INTO contingent (polling, time_frame, text_entry_limit, initiative_limit) VALUES (true, '1 day', 800, 120);
SQL
fi

if [ -n "${LF_ADMIN_INVITE_CODE:-}" ] && [ "$(psql_q -c 'SELECT count(*) FROM member')" = "0" ]; then
  log "no members yet: creating admin invite code (see LF_ADMIN_INVITE_CODE)"
  psql_q -v code="$LF_ADMIN_INVITE_CODE" -c "INSERT INTO member (invite_code, admin) VALUES (:'code', true)"
fi

# the frontend expects lf_update to have run at least once;
# run it before the loop starts so the two never overlap
log "running initial lf_update"
"$LF_CORE/lf_update" "dbname=$PGDATABASE" || log "initial lf_update failed (will retry in loop)"

log "starting lf_update loop (every ${LF_UPDATE_INTERVAL}s)"
(
  while true; do
    sleep "$LF_UPDATE_INTERVAL"
    "$LF_CORE/lf_update" "dbname=$PGDATABASE" 2>&1 | sed 's/^/[lf_update] /' || true
    "$LF_CORE/lf_update_issue_order" "dbname=$PGDATABASE" 2>&1 | sed 's/^/[lf_update_issue_order] /' || true
    "$LF_CORE/lf_update_suggestion_order" "dbname=$PGDATABASE" 2>&1 | sed 's/^/[lf_update_suggestion_order] /' || true
  done
) &

log "starting frontend on port 8080"
exec /opt/moonbridge/moonbridge /opt/webmcp/bin/mcp.lua /opt/webmcp/ /opt/liquid_feedback_frontend/ main myconfig
