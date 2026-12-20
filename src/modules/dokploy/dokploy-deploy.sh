set -euo pipefail

PROJECT="agents"
SUFFIX="dokploy.kn"
STATE_DIR=".dokploy"
STATE="$STATE_DIR/state.json"
PORT=3000
BUILD_TYPE=railpack
URL="${DOKPLOY_URL:-}"
KEY="${DOKPLOY_API_KEY:-}"
PREFIX=""
DOMAIN=""
RESET=0
DRY=0
IGNORE=(node_modules .git .dokploy __pycache__ .venv)

die() { echo "$*" >&2; exit 1; }
rand() { od -An -N3 -tx1 /dev/urandom | tr -d ' \n'; }

app_name() {
  local slug
  slug=$(basename "$ROOT" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9._-]+/-/g' | cut -c1-40)
  echo "${slug:-app}-${PREFIX}" | cut -c1-63
}

api() {
  local method=$1 path=$2 body=${3:-}
  if [[ -n "$body" ]]; then
    curl -fsS -X "$method" -H "x-api-key: $KEY" -H "content-type: application/json" -d "$body" "$URL$path"
  else
    curl -fsS -X "$method" -H "x-api-key: $KEY" "$URL$path"
  fi
}

list_files() {
  local excludes git_dir
  excludes=$(mktemp)
  printf '%s\n' "${IGNORE[@]}" >"$excludes"
  if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$ROOT" -c core.excludesFile="$excludes" ls-files -z -co --exclude-standard
  else
    git_dir=$(mktemp -d)
    git init -q --bare "$git_dir"
    GIT_DIR="$git_dir" GIT_WORK_TREE="$ROOT" \
      git -c core.excludesFile="$excludes" ls-files -z --others --exclude-standard
    rm -rf "$git_dir"
  fi
  rm -f "$excludes"
}

make_zip() {
  (cd "$ROOT" && printf '%s\n' "${FILES[@]}" | zip -q -X -@ "$1")
}

create_deployment() {
  local projects environment body
  projects=$(api GET /api/project.all)
  projects=$(jq -c --arg p "$PROJECT" '.[] | select(.name == $p or .projectId == $p)' <<<"$projects")
  [[ -n "$projects" ]] || die "project $PROJECT not found"
  environment=$(jq -r '.environments[] | select(.isDefault) | .environmentId' <<<"$projects" | head -n1)
  [[ -n "$environment" ]] || environment=$(jq -r '.environments[0].environmentId // empty' <<<"$projects")

  PREFIX=${PREFIX:-$(rand)}
  DOMAIN=${DOMAIN:-"$PREFIX.$SUFFIX"}
  APP_NAME=$(app_name)

  body=$(jq -nc --arg name "$(basename "$ROOT")" --arg appName "$APP_NAME" \
    --arg environmentId "$environment" \
    '{name:$name,appName:$appName,environmentId:$environmentId,sourceType:"drop"}')
  APP_ID=$(api POST /api/application.create "$body" | jq -r .applicationId)
  api POST /api/application.update "$(jq -nc --arg id "$APP_ID" --arg bt "$BUILD_TYPE" \
    --arg env "PORT=$PORT" '{applicationId:$id,buildType:$bt,env:$env}')" >/dev/null

  body=$(jq -nc --arg host "$DOMAIN" --argjson port "$PORT" --arg id "$APP_ID" \
    '{host:$host,port:$port,https:false,certificateType:"none",applicationId:$id,domainType:"application"}')
  DOMAIN=$(api POST /api/domain.create "$body" | jq -r .host)
  mkdir -p "$STATE_DIR"
  printf '*\n' >"$STATE_DIR/.gitignore"
  printf '{"applicationId":"%s","domain":"%s"}\n' "$APP_ID" "$DOMAIN" >"$STATE"
}

while (($#)); do
  case "$1" in
    --project) PROJECT=$2; shift 2 ;;
    --prefix) PREFIX=$2; shift 2 ;;
    --domain) DOMAIN=$2; shift 2 ;;
    --port) PORT=$2; shift 2 ;;
    --build-type) BUILD_TYPE=$2; shift 2 ;;
    --url) URL=$2; shift 2 ;;
    --api-key) KEY=$2; shift 2 ;;
    --reset) RESET=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help)
      echo "Deploy the current directory to Dokploy as a drop application."
      echo "Creates or reuses an application in the configured project and uploads a zip of tracked files."
      echo
      echo "usage: $0 [--project name] [--prefix label] [--domain fqdn] [--port port]"
      echo "       [--build-type type] [--url url] [--api-key key] [--reset] [--dry-run]"
      exit 0
      ;;
    *) die "unknown option: $1" ;;
  esac
done

ROOT=$PWD
config="$HOME/.config/dokploy/config.json"
if [[ -f "$config" ]]; then
  [[ -z "$URL" ]] && URL=$(jq -r '.url // empty' "$config" 2>/dev/null || true)
  [[ -z "$KEY" ]] && KEY=$(jq -r '.token // empty' "$config" 2>/dev/null || true)
fi
URL="${URL:-http://dokploy.kn}"
URL="${URL%/}"

mapfile -d '' -t FILES < <(list_files)
((${#FILES[@]})) || die "no files to deploy"
if ((DRY)); then
  printf '%s\n' "${FILES[@]}"
  exit 0
fi

[[ -n "$KEY" ]] || die "no API key"
APP_ID=""
STATE_DOMAIN=""
if ((!RESET)) && [[ -f "$STATE" ]]; then
  APP_ID=$(jq -r '.applicationId // empty' "$STATE" 2>/dev/null || true)
  STATE_DOMAIN=$(jq -r '.domain // empty' "$STATE" 2>/dev/null || true)
fi

if [[ -n "$APP_ID" ]] && [[ "$(curl -s -o /dev/null -w '%{http_code}' \
  -H "x-api-key: $KEY" "$URL/api/application.one?applicationId=$APP_ID")" == 200 ]]; then
  DOMAIN="$STATE_DOMAIN"
  echo "reusing application $APP_ID ($DOMAIN)"
else
  [[ -z "$DOMAIN" ]] && DOMAIN="$STATE_DOMAIN"
  create_deployment
  echo "created application $APP_ID ($DOMAIN)"
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
make_zip "$TMP/app.zip"

RESPONSE=$(curl -fsS -X POST \
  -H "x-api-key: $KEY" \
  -F "applicationId=$APP_ID" \
  -F "dropBuildPath=/" \
  -F "zip=@$TMP/app.zip;type=application/zip" \
  "$URL/api/trpc/application.dropDeployment")

[[ "$(jq -r '.result.data.json // false' <<<"$RESPONSE")" == true ]] \
  || die "drop upload was not accepted: $RESPONSE"
echo "deployed ${#FILES[@]} files to $APP_ID"
if [[ "$DOMAIN" == *".$SUFFIX" ]]; then echo "http://$DOMAIN/"; else echo "https://$DOMAIN/"; fi
