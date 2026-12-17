#!/usr/bin/env bash
# Download user profile photos (the pictures Teams shows) from Microsoft Graph
# and upload them to the Files/ area of a lakehouse through the OneLake DFS API.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/log.sh
source "${SCRIPT_DIR}/lib/log.sh"
# shellcheck source=scripts/lib/config.sh
source "${SCRIPT_DIR}/lib/config.sh"
# shellcheck source=scripts/lib/auth.sh
source "${SCRIPT_DIR}/lib/auth.sh"
# shellcheck source=scripts/lib/fabric_api.sh
source "${SCRIPT_DIR}/lib/fabric_api.sh"

GRAPH_BASE_URL="${GRAPH_BASE_URL:-https://graph.microsoft.com/v1.0}"
GRAPH_RESOURCE="${GRAPH_RESOURCE:-https://graph.microsoft.com}"
STORAGE_RESOURCE="${STORAGE_RESOURCE:-https://storage.azure.com}"
ONELAKE_DFS_URL="${ONELAKE_DFS_URL:-https://onelake.dfs.fabric.microsoft.com}"
# Refresh tokens after this many seconds (they last 60-90 minutes).
TOKEN_REFRESH_SECONDS=2700
# Power BI's maximum text value length; longer data URIs would be truncated.
PBI_MAX_TEXT_LENGTH=32766
# curl retries 408/429/5xx and honours Retry-After, which covers Graph throttling.
CURL_RETRY=(--retry 6 --retry-max-time 300)

usage() {
  cat <<'EOF'
Export user profile photos from Microsoft Graph to a lakehouse.

Teams profile pictures are the Entra ID user photos, so they are read from
Graph (GET /users/{id}/photo/$value). Each photo is written to
Files/<folder>/<user-id>.<ext>, and a manifest.jsonl with one row per user
(with or without a photo) is written to the same folder, ready to load into a
Delta table.

Usage:
  export_teams_photos.sh --env <name> --lakehouse <name> [options]

Options:
  --env <name>        Environment to load from config/<name>.env (required).
  --lakehouse <name>  Lakehouse display name in FABRIC_WORKSPACE_NAME (required).
  --folder <path>     Folder under Files/ (default: teams_user_photos).
  --team-id <id>      Only export members of this Team (its group ID).
                      Default: every enabled member user in the tenant.
  --size <WxH>        Photo size, e.g. 48x48, 96x96, 240x240, 648x648.
                      Default: the largest available (96x96 with --embed-base64).
  --embed-base64      Also put each photo in the manifest as a base64 data URI
                      (photo_data_uri) so Power BI can show it: set the column's
                      Data category to Image URL. URIs over Power BI's 32,766
                      character text limit are left null with a warning.
  --azcli             Force Azure CLI auth (az login) even if SPN credentials are set.
  -h, --help          Show this help.

Permissions:
  Service principal: Microsoft Graph application permission User.Read.All
  (or ProfilePhoto.Read.All + User.ReadBasic.All) with admin consent, and
  GroupMember.Read.All if you use --team-id. Contributor (or higher) on the
  workspace for the OneLake upload.
  Azure CLI: your own account's Graph access and a workspace role.
EOF
}

# --- Tokens -----------------------------------------------------------------

__TOKEN_TIME=-1
refresh_tokens_if_needed() {
  if (( __TOKEN_TIME < 0 || SECONDS - __TOKEN_TIME > TOKEN_REFRESH_SECONDS )); then
    GRAPH_TOKEN="$(fabric::get_token "$GRAPH_RESOURCE")"
    STORAGE_TOKEN="$(fabric::get_token "$STORAGE_RESOURCE")"
    __TOKEN_TIME=$SECONDS
  fi
}

# --- Graph ------------------------------------------------------------------

# Authenticated Graph GET returning JSON. Args: <url>
graph_get_json() {
  local url="$1" response status body
  response="$(curl -sS "${CURL_RETRY[@]}" -w $'\n%{http_code}' "$url" \
    -H "Authorization: Bearer ${GRAPH_TOKEN}")" || die "Request to ${url} failed (network error)"
  status="$(printf '%s\n' "$response" | tail -n1 | tr -d '\r')"
  body="$(printf '%s\n' "$response" | sed '$d')"
  [[ "$status" -ge 400 ]] && die "Graph GET ${url} failed (HTTP ${status}): $(jq -r '.error.message // .' <<<"$body" 2>/dev/null | head -c 300)"
  printf '%s' "$body"
}

# Write one compact JSON user per line to stdout, following @odata.nextLink.
# Args: [team_id]
list_users() {
  local team_id="${1:-}" select='id,displayName,userPrincipalName,mail' url page
  if [[ -n "$team_id" ]]; then
    url="${GRAPH_BASE_URL}/groups/${team_id}/members/microsoft.graph.user?\$select=${select}&\$top=999"
  else
    url="${GRAPH_BASE_URL}/users?\$select=${select}&\$top=999&\$filter=accountEnabled%20eq%20true%20and%20userType%20eq%20'Member'"
  fi
  while [[ -n "$url" ]]; do
    refresh_tokens_if_needed
    page="$(graph_get_json "$url")"
    jq -c '.value[]' <<<"$page"
    url="$(jq -r '."@odata.nextLink" // empty' <<<"$page")"
  done
}

# Download a user's photo. Args: <user_id> <size> <out_file>
# Echoes the content type, or nothing when the user has no photo.
download_photo() {
  local user_id="$1" size="$2" out="$3" path result status content_type
  if [[ -n "$size" ]]; then path="photos/${size}/\$value"; else path="photo/\$value"; fi
  result="$(curl -sS "${CURL_RETRY[@]}" -o "$out" -w '%{http_code} %{content_type}' \
    "${GRAPH_BASE_URL}/users/${user_id}/${path}" \
    -H "Authorization: Bearer ${GRAPH_TOKEN}")" || { echo "network error" >&2; return 1; }
  result="$(tr -d '\r' <<<"$result")"
  status="${result%% *}"
  content_type="${result#* }"
  case "$status" in
    200) printf '%s' "${content_type:-image/jpeg}" ;;
    404) return 0 ;;  # no photo set
    *)   echo "HTTP ${status}: $(head -c 300 "$out")" >&2; return 1 ;;
  esac
}

# --- OneLake ----------------------------------------------------------------

# Upload a local file to OneLake (create, append, flush). Args: <local_file> <url>
onelake_upload() {
  local file="$1" url="$2" size status
  size="$(wc -c <"$file" | tr -d ' ')"
  local -a auth=(-H "Authorization: Bearer ${STORAGE_TOKEN}" -H "x-ms-version: 2023-11-03")

  status="$(curl -sS "${CURL_RETRY[@]}" -o /dev/null -w '%{http_code}' -X PUT "${url}?resource=file" \
    "${auth[@]}" -H "Content-Length: 0")"
  [[ "$status" -ge 300 ]] && { echo "create failed (HTTP ${status})" >&2; return 1; }

  if (( size > 0 )); then
    status="$(curl -sS "${CURL_RETRY[@]}" -o /dev/null -w '%{http_code}' -X PATCH "${url}?action=append&position=0" \
      "${auth[@]}" -H "Content-Type: application/octet-stream" --data-binary "@${file}")"
    [[ "$status" -ge 300 ]] && { echo "append failed (HTTP ${status})" >&2; return 1; }
  fi

  status="$(curl -sS "${CURL_RETRY[@]}" -o /dev/null -w '%{http_code}' -X PATCH "${url}?action=flush&position=${size}" \
    "${auth[@]}" -H "Content-Length: 0")"
  [[ "$status" -ge 300 ]] && { echo "flush failed (HTTP ${status})" >&2; return 1; }
  return 0
}

# Find a lakehouse ID by display name. Args: <workspace_id> <name>
resolve_lakehouse_id() {
  local ws_id="$1" name="$2" id
  __fabric_call GET "${FABRIC_API_BASE_URL}/workspaces/${ws_id}/lakehouses"
  [[ "$__API_LAST_STATUS" -ge 400 ]] && die "Failed to list lakehouses (HTTP ${__API_LAST_STATUS}): $(jq -r '[.errorCode, .message] | map(select(.)) | join(": ")' <<<"$__API_LAST_BODY" 2>/dev/null)"
  id="$(jq -r --arg n "$name" '.value[] | select(.displayName == $n) | .id' <<<"$__API_LAST_BODY" | head -n1)"
  [[ -z "$id" ]] && die "Lakehouse '${name}' not found in workspace '${FABRIC_WORKSPACE_NAME}'"
  printf '%s' "$id"
}

# --- Main -------------------------------------------------------------------

main() {
  local env_name="" lakehouse="" folder="teams_user_photos" team_id="" size="" embed="false"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env) env_name="${2:-}"; shift 2 ;;
      --lakehouse) lakehouse="${2:-}"; shift 2 ;;
      --folder) folder="${2:-}"; shift 2 ;;
      --team-id) team_id="${2:-}"; shift 2 ;;
      --size) size="${2:-}"; shift 2 ;;
      --embed-base64) embed="true"; shift ;;
      --azcli) fabric::use_azcli; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown argument: $1" ;;
    esac
  done
  [[ -z "$env_name" ]] && { usage; die "Missing required --env"; }
  [[ -z "$lakehouse" ]] && { usage; die "Missing required --lakehouse"; }
  [[ -n "$size" && ! "$size" =~ ^[0-9]+x[0-9]+$ ]] && die "--size must look like 240x240"
  folder="${folder#/}"; folder="${folder%/}"
  if [[ "$embed" == "true" && -z "$size" ]]; then
    size="96x96"
    log_info "--embed-base64 without --size: using 96x96 to stay under Power BI's text limit"
  fi

  fabric::load_config "$env_name"
  FABRIC_TOKEN="$(fabric::get_token)"
  export FABRIC_TOKEN
  local ws_id lh_id
  ws_id="$(fabric::resolve_workspace_id "$FABRIC_WORKSPACE_NAME")"
  lh_id="$(resolve_lakehouse_id "$ws_id" "$lakehouse")"
  local base_url="${ONELAKE_DFS_URL}/${ws_id}/${lh_id}/Files/${folder}"
  log_info "Writing photos to '${FABRIC_WORKSPACE_NAME}' / '${lakehouse}' / Files/${folder}"

  refresh_tokens_if_needed

  local work
  work="$(mktemp -d)"
  # Expand now: $work is local and out of scope when the EXIT trap runs.
  # shellcheck disable=SC2064
  trap "rm -rf '${work}'" EXIT
  local users_file="${work}/users.jsonl" manifest="${work}/manifest.jsonl" photo="${work}/photo.bin"
  local uri_file="${work}/data_uri.txt"
  : >"$manifest"

  list_users "$team_id" >"$users_file"
  local total
  total="$(wc -l <"$users_file" | tr -d ' ')"
  log_info "Found ${total} user(s)${team_id:+ in team ${team_id}}"

  local extracted_at saved=0 missing=0 failed=0 n=0
  extracted_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  local user id upn content_type ext file_path error bytes
  while IFS= read -r user; do
    n=$((n + 1))
    id="$(jq -r '.id' <<<"$user")"
    upn="$(jq -r '.userPrincipalName // ""' <<<"$user")"
    content_type="" file_path="" error="" bytes=0
    : >"$uri_file"
    refresh_tokens_if_needed

    if content_type="$(download_photo "$id" "$size" "$photo" 2>"${work}/err")"; then
      if [[ -n "$content_type" ]]; then
        case "$content_type" in
          image/png*) ext=png ;; image/gif*) ext=gif ;; image/bmp*) ext=bmp ;; *) ext=jpg ;;
        esac
        if onelake_upload "$photo" "${base_url}/${id}.${ext}" 2>"${work}/err"; then
          file_path="Files/${folder}/${id}.${ext}"
          bytes="$(wc -c <"$photo" | tr -d ' ')"
          saved=$((saved + 1))
          if [[ "$embed" == "true" ]]; then
            { printf 'data:%s;base64,' "${content_type%%;*}"; base64 -w0 "$photo"; } >"$uri_file"
            if (( $(wc -c <"$uri_file") > PBI_MAX_TEXT_LENGTH )); then
              log_warn "[${n}/${total}] ${upn}: data URI is $(wc -c <"$uri_file" | tr -d ' ') chars, over Power BI's ${PBI_MAX_TEXT_LENGTH} limit; leaving photo_data_uri null (try a smaller --size)"
              : >"$uri_file"
            fi
          fi
          log_debug "[${n}/${total}] ${upn}: saved ${file_path}"
        else
          error="upload: $(<"${work}/err")"
        fi
      else
        missing=$((missing + 1))
        log_debug "[${n}/${total}] ${upn}: no photo"
      fi
    else
      error="download: $(<"${work}/err")"
    fi

    if [[ -n "$error" ]]; then
      failed=$((failed + 1))
      log_warn "[${n}/${total}] ${upn}: ${error}"
    fi
    (( n % 100 == 0 )) && log_info "Processed ${n}/${total}"

    jq -c --arg path "$file_path" --arg ct "$content_type" --argjson bytes "$bytes" \
      --arg err "$error" --arg at "$extracted_at" \
      --rawfile uri "$uri_file" '
      def nullify: if . == "" then null else . end;
      {
        user_id: .id, user_principal_name: .userPrincipalName,
        display_name: .displayName, mail: .mail,
        has_photo: ($path != ""), file_path: ($path | nullify),
        content_type: ($ct | nullify), size_bytes: (if $path != "" then $bytes else null end),
        photo_data_uri: ($uri | nullify),
        error: ($err | nullify), extracted_at_utc: $at
      }' <<<"$user" >>"$manifest"
  done <"$users_file"

  onelake_upload "$manifest" "${base_url}/manifest.jsonl" || die "Failed to upload manifest.jsonl"
  log_info "Done. Saved: ${saved}, no photo: ${missing}, failed: ${failed}. Manifest: Files/${folder}/manifest.jsonl"
  [[ "$failed" -gt 0 ]] && die "${failed} user(s) failed"
  return 0
}

main "$@"
