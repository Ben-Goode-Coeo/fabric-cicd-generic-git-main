#!/usr/bin/env bash
# Import Fabric item definitions from a local folder into a workspace using the Bulk Import Item Definitions API.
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

usage() {
  cat <<'EOF'
Import Fabric item definitions from a local folder into a workspace.

Usage:
  import_workspace.sh --env <name> [options]

Options:
  --env <name>              Environment to load from config/<name>.env (required).
  --source <dir>            Folder holding item definitions (default: fabric).
  --allow-pairing-by-name   Pair items by display name and type when no logical
                            ID exists in the source (default: off).
  --no-theme-refresh        Skip refreshing the 'Display Mode' and 'Theme Colours'
                            tables after the import (see refresh_theme_tables.sh).
  --dry-run                 Build and validate the payload without calling Fabric.
  --azcli                   Force Azure CLI auth (az login) even if SPN credentials are set.
  -h, --help                Show this help.

Configuration variables (from config/<name>.env or the environment):
  FABRIC_TENANT_ID, FABRIC_CLIENT_ID, FABRIC_CLIENT_SECRET, FABRIC_WORKSPACE_NAME
EOF
}

# Build the bulk import request body from every file under the source folder.
# Args: <source_dir> <allow_pairing_by_name:true|false>
# Echoes the request JSON.
build_request_body() {
  local source_dir="$1" allow_pairing="$2"
  local file

  # Stream one "<path>TAB<base64>" record per file into a single jq process.
  # Records start with \001 so the line wraps base64 adds can be stripped in bulk.
  while IFS= read -r -d '' file; do
    printf '\001%s\t' "${file#"${source_dir}/"}"
    base64 < "$file" || return 1
  done < <(find "$source_dir" -type f -print0 | sort -z) \
    | tr -d '\r\n' \
    | tr '\001' '\n' \
    | jq -ncR \
      --argjson pairing "$allow_pairing" \
      '{
        definitionParts: [
          inputs | select(length > 0) | split("\t")
          | {path: ("/" + .[0]), payload: .[1], payloadType: "InlineBase64"}
        ],
        options: {allowPairingByName: $pairing}
      }'
}

# Fail if any report visual.json has a key, top level or under .visual, set to
# null (e.g. "objects": null): Fabric rejects the whole report with
# "Invalid type. Expected Object but got Null".
# Args: <source_dir>
check_null_visual_keys() {
  local source_dir="$1" bad
  bad="$(find "$source_dir" -path '*/definition/pages/*' -name visual.json -print0 \
    | xargs -0 -r jq -r '
        [(to_entries[] | select(.value == null) | .key),
         ((.visual | objects) | to_entries[] | select(.value == null) | "visual.\(.key)")]
        | select(length > 0) | "  \(input_filename): \(join(", "))"' \
    | tr -d '\r')"
  if [[ -n "$bad" ]]; then
    log_error "Visuals with null keys, which Fabric will reject:"
    printf '%s\n' "${bad//"${source_dir}/"/}" >&2
    die "Remove those keys (scripts/apply_theme_colours.sh does this) and retry"
  fi
}

main() {
  local env_name="" source_dir="" allow_pairing="false" dry_run="false" theme_refresh="true"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env) env_name="${2:-}"; shift 2 ;;
      --azcli) fabric::use_azcli; shift ;;
      --source) source_dir="${2:-}"; shift 2 ;;
      --allow-pairing-by-name) allow_pairing="true"; shift ;;
      --no-theme-refresh) theme_refresh="false"; shift ;;
      --dry-run) dry_run="true"; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown argument: $1" ;;
    esac
  done

  [[ -z "$env_name" ]] && { usage; die "Missing required --env"; }

  source_dir="${source_dir:-${FABRIC_REPO_ROOT}/fabric}"
  [[ -d "$source_dir" ]] || die "Source folder not found: ${source_dir}"
  # Strip any trailing slash for consistent path math.
  source_dir="${source_dir%/}"

  local file_count
  file_count="$(find "$source_dir" -type f | wc -l | tr -d ' ')"
  [[ "$file_count" == "0" ]] && die "No files found under ${source_dir}"

  check_null_visual_keys "$source_dir"

  log_info "Building request body from ${file_count} files in ${source_dir}"
  local request_body
  request_body="$(build_request_body "$source_dir" "$allow_pairing")"

  # Validate the payload as well-formed JSON before going further.
  jq empty <<<"$request_body" || die "Constructed request body is not valid JSON"
  local part_count
  part_count="$(jq '.definitionParts | length' <<<"$request_body")"
  log_info "Request body contains ${part_count} definition parts (allowPairingByName: ${allow_pairing})"

  if [[ "$dry_run" == "true" ]]; then
    log_info "Dry run requested; skipping authentication and import"
    log_info "$request_body"
    #jq '{definitionParts: (.definitionParts | map({path})), options}' <<<"$request_body"
    return 0
  fi

  fabric::load_config "$env_name"

  log_info "Authenticating to tenant ${FABRIC_TENANT_ID}"
  FABRIC_TOKEN="$(fabric::get_token)"
  export FABRIC_TOKEN

  local ws_id
  if [[ -n "${FABRIC_WORKSPACE_ID:-}" ]]; then
    ws_id="$FABRIC_WORKSPACE_ID"
    log_info "Using workspace ID from config: ${ws_id}"
  else
    log_info "Resolving workspace '${FABRIC_WORKSPACE_NAME}'"
    ws_id="$(fabric::resolve_workspace_id "$FABRIC_WORKSPACE_NAME")"
  fi
  log_info "Workspace ID: ${ws_id}"

  log_info "Importing item definitions"
  log_info "ws_id = ${ws_id}"
  local result
  result="$(fabric::bulk_import "$ws_id" "$request_body")"

  # Summarize per-item results.
  log_info "Import results:"
  jq -r '.importItemDefinitionsDetails[]
    | "  [\(.operationStatus)] \(.operationType) \(.itemType) \"\(.itemDisplayName)\" (\(.itemId))"' \
    <<<"$result" >&2

  local failed
  failed="$(jq '[.importItemDefinitionsDetails[] | select(.operationStatus == "Failed")] | length' <<<"$result")"
  if [[ "$failed" != "0" ]]; then
    die "${failed} item(s) failed to import"
  fi

  log_info "Import complete; all items succeeded"

  # Import deploys models without data; fill the Display Mode table so the
  # Light/Dark mode filter has a Dark row to match.
  if [[ "$theme_refresh" == "true" ]]; then
    FABRIC_WORKSPACE_ID="$ws_id" \
      bash "${SCRIPT_DIR}/refresh_theme_tables.sh" --env "$env_name" --source "$source_dir"
  else
    log_info "Skipping theme table refresh (--no-theme-refresh)"
  fi
}

main "$@"
