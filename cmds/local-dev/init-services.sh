#! /bin/bash

# Non-interactive half of init.sh: schemas, ACLs, seed files and auto-path
# rules, all run inside the containers. Safe to re-run. Used directly by the
# dc-showcase e2e suite (dc-showcase-deployment/cmds/e2e/up.sh).
#
# Usage: init-services.sh [username]
# Username defaults to $CAS_ID, then whoami.

set -e

ROOT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"
cd $ROOT_DIR
# CAS_ID from the shell, else local-dev .env
ENV_FILE=$ROOT_DIR/../../compose/local-dev/.env
if [[ -z "$CAS_ID" && -f $ENV_FILE ]]; then
  CAS_ID=$(grep -E '^CAS_ID=' $ENV_FILE | cut -d= -f2-)
fi
USERNAME=${1:-${CAS_ID:-$(whoami)}}

# install the pg cask tables and add the admin users
./dc.sh exec -T cask cask init-pg
./dc.sh exec -T cask cask -i admin acl user-role-set $USERNAME admin
./dc.sh exec -T cask cask -i admin acl user-role-set dagster admin
./dc.sh exec -T cask cask -i admin acl user-role-set dcs-gateway admin
./dc.sh exec -T cask cask -i admin acl user-role-set bridge admin

# install digtk's pg schemas: collection_registry (collection registrations,
# the queue/results store Dagster's item jobs use) and the reporting schema
# every derivative step writes to (--reporting-job-id). Run in dagster-daemon,
# which has digtk and its DIGTK_POSTGRES_* / DIGTK_REPORTING_PG_* env.
./dc.sh exec -T dagster-daemon digtk state init-pg
./dc.sh exec -T dagster-daemon digtk reporting init-db

# cask partition-key rules, loaded inside the cask container
./dc.sh cp "$ROOT_DIR/../../../argonath/cask/auto-path-rules.json" cask:/tmp/auto-path-rules.json
./dc.sh exec -T cask cask -i admin auto-path load /tmp/auto-path-rules.json

# install dc-showcase's dcf schema and gold seed files (hero banner, browse
# by images; existing files are kept), plus its ES index configs under
# gold elasticsearch/<version>/ for es_migrate_2_create_write_index. Needs the dc-showcase stack up
# (dc-showcase-deployment/cmds/local-dev/up.sh); dc.sh has no -f, so run it
# from dc-showcase's compose dir. dc-showcase-deployment is a sibling of
# argonath-deployment, three levels up from here.
DCS_DEPLOY_DIR="$ROOT_DIR/../../../dc-showcase-deployment"
(
  cd "$DCS_DEPLOY_DIR/compose/local-dev" || exit 1
  "$DCS_DEPLOY_DIR/cmds/local-dev/dc.sh" exec -T client node bin/init-db.js
  # admin user, like prod's init Job
  "$DCS_DEPLOY_DIR/cmds/local-dev/dc.sh" exec -T -e CASK_USER=dcs-gateway client node bin/init-cask.js
)

# dc-showcase client's runtime cask user needs gold write (ACL is enabled)
# user and gold path come from the running client
DCS_ENV() {
  (cd "$DCS_DEPLOY_DIR/compose/local-dev" && "$DCS_DEPLOY_DIR/cmds/local-dev/dc.sh" exec -T client printenv "$1")
}
DCS_CASK_USER=$(DCS_ENV CASK_USER)
DCS_GOLD_PATH=$(DCS_ENV CASK_GOLD_BASE_PATH)
./dc.sh exec -T cask cask -i admin acl role-add dc-showcase-service
./dc.sh exec -T cask cask -i admin acl user-role-set ${DCS_CASK_USER:-dc-dev-service} dc-showcase-service
./dc.sh exec -T cask cask -i admin acl permission-set ${DCS_GOLD_PATH:-/gold/digital-dev} dc-showcase-service write -t role
