#!/usr/bin/env bash
# Apply the 'Theme Colours' light/dark conditional formatting from a template
# report to every other report in the fabric/ tree.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/log.sh
source "${SCRIPT_DIR}/lib/log.sh"

THEME_JQ="${SCRIPT_DIR}/lib/theme_colours.jq"
FABRIC_REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

usage() {
  cat <<'EOF'
Apply 'Theme Colours' conditional formatting to reports.

First, every visual type a report uses that the template lacks (text boxes
and images aside) is added to the template:
  - one such visual is copied onto the template page "New Visual Types",
    without its fields, filters or formatting that reads the report's model;
  - each hard-coded colour on that type that the rules in
    scripts/lib/theme_colours.jq leave unbound gets a light/dark measure in
    the template's Theme Colours table, 'Colour <Type> <Object> <Property>':
    the light value is the report's colour, the dark value is taken from the
    matching palette colour or guessed. Step 1 copies these to every model,
    and step 5 binds the colour to its measure;
  - an entry is added to the template change log (--template-log) saying
    what was added and what is left to do in the template.

Then, for each report (other than the template) the script:
  1. Copies the 'Theme Colours' and 'Display Mode' tables from the template
     semantic model into the report's semantic model, if they are missing.
     Measures that depend on template-only measures are left out. Where the
     report's model already has a Theme Colours table, its colour measures
     are given the template's light/dark values, and colour measures it lacks
     are added.
  2. Copies the template's custom theme (fonts, palette) into the report,
     if the report has no custom theme.
  3. Replaces the Light/Dark selector with the Light/Dark buttons copied from
     the --buttons-from report, on every page (tooltip pages excepted):
       - the 'Display Mode' slicer stays (the colour measures read it) but is
         hidden; pages without one get a hidden copy;
       - a "Dark" button (shown in light mode) and a "Light" button (shown in
         dark mode) are stacked where the slicer was, or top-right;
       - "Light Mode" and "Dark Mode" bookmarks are written so that each sets
         the slicer on every page and swaps which button is visible.
     The template report gets this step too, and nothing else.
  4. Covers every page (tooltip pages excepted) that is not already covered
     by a visible shape or image with a copy of the template's background
     shape: a shape filled with 'Colour Background', exactly the size of the
     canvas with no padding, at the bottom layer, since a page's own
     background cannot be bound to a measure. Background shapes already on a
     page are refitted to the canvas the same way. If a
     visual already sits at the bottom layer, every visual on the page moves
     up one layer to make room.
  5. Binds visual colours to the Theme Colours measures (see
     scripts/lib/theme_colours.jq for the full list):
       - colours the template binds to a Theme Colours measure are copied
         from the template visual of the same type (the first one in page
         order, the "New Visual Types" page last), wherever they apply to
         any visual of the type (not to one field) and the report's model
         has the measures. They replace unset, hard-coded and Theme
         Colours-bound colours; series colours are not copied onto visuals
         with several series. Non-colour formatting is not copied;
       - remaining unset colours on data visuals (background, border, title, subtitle,
         axes, gridlines, legend, data labels, cards, button slicers, table
         cells) get the measure for their role;
       - hard-coded hex colours on any visual, buttons and shapes included,
         are bound to the measure whose light or dark value is nearest, among
         those suited to the property (fill, text or line).

Colours that already have another source (a measure, rule or gradient) are
left alone, as are text boxes, whose colours Power BI cannot bind to a
measure. Hard-coded hex colours are kept with --keep-literals. Running the
script twice changes nothing the second time.

Usage:
  apply_theme_colours.sh [options]

Options:
  --source <dir>      Folder holding item definitions (default: fabric).
  --template <name>   Report whose model and theme are the source of truth
                      (default: "BT Theme").
  --report <name>     Only process this report (repeatable). Default: all.
  --keep-literals     Do not replace hard-coded hex colours.
  --buttons-from <name>
                      Report to copy the Light/Dark buttons and the hidden
                      Display Mode slicer from; it must have "Light Mode" and
                      "Dark Mode" bookmarks (default: the template).
  --no-toggle         Do not add the Light/Dark buttons to pages.
  --no-background     Do not add the background shape to pages.
  --no-new-types      Do not add visual types the template lacks to it.
  --template-log <file>
                      Where to log visual types added to the template
                      (default: docs/theme-template-changes.md).
  --check             Change nothing; exit 1 if any report needs updating.
  -h, --help          Show this help.
EOF
}

CHECK="false"
# write_if_changed usually runs at the end of a pipeline (a subshell), so the
# count of changed files is kept in a file rather than a variable.
PENDING_FILE="$(mktemp)"
trap 'rm -f "$PENDING_FILE"' EXIT
pending_count() { wc -l <"$PENDING_FILE" | tr -d ' '; }

# Write stdin to <target> when its content differs. JSON files are compared
# semantically so formatting-only differences are not rewritten.
# Args: <target> <kind:json|text>
write_if_changed() {
  local target="$1" kind="$2" tmp
  tmp="$(mktemp)"
  # jq on Windows emits CRLF; keep the repo's LF line endings.
  tr -d '\r' >"$tmp"
  if [[ -f "$target" ]]; then
    if [[ "$kind" == "json" ]]; then
      if [[ "$(jq -S . "$target")" == "$(jq -S . "$tmp")" ]]; then rm -f "$tmp"; return 0; fi
    elif cmp -s "$target" "$tmp"; then
      rm -f "$tmp"; return 0
    fi
  fi
  echo "$target" >>"$PENDING_FILE"
  if [[ "$CHECK" == "true" ]]; then
    log_warn "Needs update: ${target#"${FABRIC_REPO_ROOT}/"}"
    rm -f "$tmp"
  else
    mkdir -p "$(dirname "$target")"
    mv "$tmp" "$target"
    log_info "Updated ${target#"${FABRIC_REPO_ROOT}/"}"
  fi
}

# Read the light/dark hex pair of every simple colour measure in the template's
# Theme Colours table, e.g.
#   measure 'Colour Text' = IF ( [Display Mode Selected] = "Dark", "#F7F7F7", "#2A2A2A" )
# Echoes {"Colour Text": {"dark": "#F7F7F7", "light": "#2A2A2A"}, ...}
read_colours() {
  local tmdl="$1"
  tr -d '\r' <"$tmdl" \
    | sed -nE "s/^[[:space:]]*measure '([^']+)'[[:space:]]*=[[:space:]]*IF[[:space:]]*\([[:space:]]*\[Display Mode Selected\][[:space:]]*=[[:space:]]*\"Dark\"[[:space:]]*,[[:space:]]*\"(#[0-9A-Fa-f]{6})\"[[:space:]]*,[[:space:]]*\"(#[0-9A-Fa-f]{6})\".*/\1\t\2\t\3/p" \
    | jq -Rn '[inputs | split("\t") | {key: .[0], value: {dark: .[1], light: .[2]}}] | from_entries'
}

# Print a TMDL table file without the measures that reference a measure
# defined outside that table (e.g. 'Colour Variance' -> [Variance vs Target %]),
# so the copied table still validates in a model that lacks them.
# Dropped measure names are written to stderr as "DROPPED <name>".
strip_unresolved_measures() {
  tr -d '\r' <"$1" | awk '
    # Pass 1 (first copy of the input): collect measure and column names.
    NR == FNR {
      if (match($0, /^\t(measure|column) /)) {
        n = substr($0, RLENGTH + 1)
        if (n ~ /^'\''/) { sub(/^'\''/, "", n); sub(/'\''.*/, "", n) } else { sub(/[ =].*/, "", n) }
        known[n] = 1
      }
      next
    }
    function unresolved(text,   s, ref) {
      s = text
      # Unqualified [Name] references only; Table[Column] is left alone.
      while (match(s, /(^|[^]'\''A-Za-z0-9_])\[[^]]+\]/)) {
        ref = substr(s, RSTART, RLENGTH)
        sub(/^[^[]*\[/, "", ref); sub(/\]$/, "", ref)
        if (!(ref in known)) return 1
        s = substr(s, RSTART + RLENGTH)
      }
      return 0
    }
    function flush() {
      if (block != "") {
        if (is_measure && unresolved(block)) print "DROPPED " name > "/dev/stderr"
        else printf "%s", block
      }
      block = ""; has_member = 0; is_measure = 0; name = ""
    }
    /^\t\/\/\// { if (has_member) flush(); block = block $0 "\n"; next }
    /^\t[^\t]/ {
      if (has_member) flush()
      has_member = 1
      if ($0 ~ /^\tmeasure /) {
        is_measure = 1
        name = $0; sub(/^\tmeasure '\''?/, "", name); sub(/'\''? *=.*/, "", name)
      }
      block = block $0 "\n"; next
    }
    /^\t\t/ || /^[[:space:]]*$/ { if (block != "") { block = block $0 "\n"; next } }
    { flush(); print }
    END { flush() }
  ' - <(tr -d '\r' <"$1")
}

# Ensure the report's semantic model has the Theme Colours and Display Mode tables.
# Args: <model_dir> <template_model_dir>
sync_model() {
  local model_dir="$1" template_model="$2"
  local table src dst model_tmdl
  model_tmdl="${model_dir}/definition/model.tmdl"
  [[ -f "$model_tmdl" ]] || { log_warn "No TMDL model at ${model_dir}; skipping model update"; return 1; }

  for table in "Display Mode" "Theme Colours"; do
    src="${template_model}/definition/tables/${table}.tmdl"
    dst="${model_dir}/definition/tables/${table}.tmdl"
    if [[ ! -f "$dst" ]]; then
      local dropped
      dropped="$(mktemp)"
      strip_unresolved_measures "$src" 2>"$dropped" | write_if_changed "$dst" text
      while read -r _ measure; do
        log_info "  Left out measure '${measure}' (depends on measures only in the template model)"
      done <"$dropped"
      rm -f "$dropped"
    fi
    if ! tr -d '\r' <"$model_tmdl" | grep -Fxq "ref table '${table}'"; then
      { tr -d '\r' <"$model_tmdl" | sed -e '$a\'; echo "ref table '${table}'"; } | write_if_changed "$model_tmdl" text
    fi
  done

  sync_colour_values "${model_dir}/definition/tables/Theme Colours.tmdl" \
    "${template_model}/definition/tables/Theme Colours.tmdl"
}

# Give an existing Theme Colours table the template's light/dark values: each
# simple colour measure, e.g.
#   measure 'Colour Text' = IF ( [Display Mode Selected] = "Dark", "#FFFFFF", "#2A2A2A" )
# takes the template's definition line (its lineageTag and other properties are
# kept), and colour measures the table lacks are appended from the template.
# Args: <theme_colours_tmdl> <template_theme_colours_tmdl>
sync_colour_values() {
  local dst="$1" src="$2" missing
  [[ -f "$dst" ]] || return 0
  missing="$(mktemp)"
  awk -v missing="$missing" '
    function simple(line) {
      return line ~ /^\tmeasure '\''[^'\'']+'\'' = IF \( \[Display Mode Selected\] = "Dark", "#[0-9A-Fa-f]{6}", "#[0-9A-Fa-f]{6}" \)[ \t]*$/
    }
    function name_of(line,   n) { n = line; sub(/^\tmeasure '\''/, "", n); sub(/'\''.*/, "", n); return n }
    # Pass 1: the template. Keep each simple colour measure line and its whole
    # block (doc comments above, properties below) in template order.
    NR == FNR {
      if ($0 ~ /^\t\/\/\//) { doc = doc $0 "\n"; next }
      if (simple($0)) {
        cur = name_of($0); order[++n] = cur; line[cur] = $0; block[cur] = doc $0 "\n"; doc = ""; next
      }
      if (cur != "" && $0 ~ /^\t\t/) { block[cur] = block[cur] $0 "\n"; next }
      cur = ""; doc = ""; next
    }
    # Pass 2: the report table.
    simple($0) && (name_of($0) in line) { seen[name_of($0)] = 1; print line[name_of($0)]; next }
    { print }
    END {
      for (i = 1; i <= n; i++) if (!(order[i] in seen)) {
        printf "\n%s", block[order[i]]
        print order[i] > missing
      }
    }
  ' <(tr -d '\r' <"$src") <(tr -d '\r' <"$dst") | write_if_changed "$dst" text
  while IFS= read -r measure; do
    log_info "  Added colour measure '${measure}' from the template"
  done <"$missing"
  rm -f "$missing"
}

# Copy the template's custom theme into the report when it has none.
# Args: <report_dir> <template_report_dir>
sync_theme() {
  local report_dir="$1" template_report="$2"
  local report_json="${report_dir}/definition/report.json"
  local template_json="${template_report}/definition/report.json"
  [[ -f "$report_json" ]] || return 0

  if [[ "$(jq -r '.themeCollection.customTheme.name // empty' "$report_json")" != "" ]]; then
    log_debug "  Report already has a custom theme; leaving it"
    return 0
  fi

  local theme_name theme_path
  theme_name="$(jq -r '.themeCollection.customTheme.name // empty' "$template_json" | tr -d '\r')"
  [[ -z "$theme_name" ]] && return 0
  theme_path="$(jq -r --arg n "$theme_name" \
    '.resourcePackages[]? | select(.type == "RegisteredResources") | .items[] | select(.name == $n) | .path' \
    "$template_json" | tr -d '\r')"

  tr -d '\r' <"${template_report}/StaticResources/RegisteredResources/${theme_path}" \
    | write_if_changed "${report_dir}/StaticResources/RegisteredResources/${theme_path}" text

  jq --slurpfile tpl "$template_json" --arg n "$theme_name" --arg p "$theme_path" '
    .themeCollection.customTheme = $tpl[0].themeCollection.customTheme
    | .resourcePackages = (.resourcePackages // [])
    | if any(.resourcePackages[]; .type == "RegisteredResources") then .
      else .resourcePackages += [{name: "RegisteredResources", type: "RegisteredResources", items: []}] end
    | .resourcePackages |= map(
        if .type == "RegisteredResources" and (any(.items[]; .name == $n) | not)
        then .items += [{name: $n, path: $p, type: "CustomTheme"}] else . end)
  ' "$report_json" | write_if_changed "$report_json" json
}

# 20 random hex characters, the ID format Power BI uses for visuals and filters.
new_id() { od -An -tx1 -N10 /dev/urandom | tr -d ' \n'; }

# --- Light/Dark mode buttons -------------------------------------------------
# The mode is chosen with two stacked buttons per page: "Dark" (shown in light
# mode) and "Light" (shown in dark mode). Each fires a bookmark that sets the
# page's 'Display Mode' slicer, which stays on the page but hidden because
# [Display Mode Selected] reads it, and swaps which button is visible.

# jq, minus the CRLF line endings it emits on Windows.
jqr() { jq "$@" | tr -d '\r'; }

LIGHT_BOOKMARK="Light Mode"
DARK_BOOKMARK="Dark Mode"

# jq: true for a slicer on 'Display Mode'[Mode].
MODE_SLICER_JQ='((.visual.visualType // "") | test("slicer"; "i"))
  and ([.visual.query.queryState[]?.projections[]?.field.Column
        | select(.Expression.SourceRef.Entity == "Display Mode" and .Property == "Mode")] | length > 0)'
# jq: the bookmark id an action button links to ("" otherwise).
BUTTON_LINK_JQ='if .visual.visualType == "actionButton"
  then ([.visual.visualContainerObjects.visualLink[]?.properties.bookmark.expr.Literal.Value // empty][0] // "" | ltrimstr("'"'"'") | rtrimstr("'"'"'"))
  else "" end'

# Echo the id of the report's bookmark called <display_name>, if any.
find_bookmark_id() {
  local report_dir="$1" display_name="$2" f
  for f in "${report_dir}"/definition/bookmarks/*.bookmark.json; do
    [[ -f "$f" ]] || continue
    jq -r --arg n "$display_name" 'select(.displayName == $n) | .name' "$f" | tr -d '\r'
  done | head -1
}

# Echo the first visual.json in <report_dir> matching jq filter <filter>.
find_visual() {
  local report_dir="$1" filter="$2" bm="${3:-}" visual
  while IFS= read -r -d '' visual; do
    if jq -e --arg bm "$bm" "$filter" "$visual" >/dev/null; then echo "$visual"; return 0; fi
  done < <(find "${report_dir}/definition/pages" -name visual.json -print0 | sort -z)
  return 1
}

# Echo "<slicer>\t<dark button>\t<light button>" visual.json paths from the
# report the buttons are copied from.
find_mode_templates() {
  local src="$1" dark_bm light_bm slicer dark light
  dark_bm="$(find_bookmark_id "$src" "$DARK_BOOKMARK")"
  light_bm="$(find_bookmark_id "$src" "$LIGHT_BOOKMARK")"
  [[ -n "$dark_bm" && -n "$light_bm" ]] \
    || { log_warn "'$(basename "$src" .Report)' has no '${DARK_BOOKMARK}'/'${LIGHT_BOOKMARK}' bookmarks"; return 1; }
  slicer="$(find_visual "$src" "$MODE_SLICER_JQ")" \
    || { log_warn "'$(basename "$src" .Report)' has no 'Display Mode' slicer"; return 1; }
  dark="$(find_visual "$src" "(${BUTTON_LINK_JQ}) == \$bm" "$dark_bm")" \
    || { log_warn "'$(basename "$src" .Report)' has no button linked to '${DARK_BOOKMARK}'"; return 1; }
  light="$(find_visual "$src" "(${BUTTON_LINK_JQ}) == \$bm" "$light_bm")" \
    || { log_warn "'$(basename "$src" .Report)' has no button linked to '${LIGHT_BOOKMARK}'"; return 1; }
  printf '%s\t%s\t%s\n' "$slicer" "$dark" "$light"
}

# Write the Light Mode / Dark Mode bookmark for the pages in <pages_json>
# ([{page, slicers: [{name, filter}], dark: [names], light: [names]}]).
# Args: <report_dir> <bookmark_id> <display_name> <mode:Light|Dark> <pages_json>
write_mode_bookmark() {
  local report_dir="$1" id="$2" display_name="$3" mode="$4" pages="$5"
  jq --arg id "$id" --arg dn "$display_name" --arg mode "$mode" '
    . as $pages |
    def col: {Column: {Expression: {SourceRef: {Entity: "Display Mode"}}, Property: "Mode"}};
    def hidden: {display: {mode: "hidden"}};
    def button($hide): {singleVisual: ({visualType: "actionButton", objects: {}} + (if $hide then hidden else {} end))};
    def slicer:
      (if .filter then {filters: {byExpr: [{name: .filter, type: "Categorical", expression: col, howCreated: 0}]}} else {} end)
      + {singleVisual: ({
          visualType: "advancedSlicerVisual",
          objects: {merge: {
            general: [{properties: {filter: {filter: {
              Version: 2,
              From: [{Name: "d", Entity: "Display Mode", Type: 0}],
              Where: [{Condition: {In: {
                Expressions: [{Column: {Expression: {SourceRef: {Source: "d"}}, Property: "Mode"}}],
                Values: [[{Literal: {Value: "'"'"'\($mode)'"'"'"}}]]}}}]}}}}],
            selection: [{properties: {strictSingleSelect: {expr: {Literal: {Value: "true"}}}}}]}}
        } + hidden)};
    {
      "$schema": "https://developer.microsoft.com/json-schemas/fabric/item/report/definition/bookmark/2.2.0/schema.json",
      displayName: $dn,
      name: $id,
      options: {
        targetVisualNames: [$pages[] | (.slicers[].name), .dark[], .light[]],
        suppressActiveSection: true
      },
      explorationState: {
        version: "1.3",
        activeSection: $pages[0].page,
        sections: ($pages | map({key: .page, value: {visualContainers: (
          [(.slicers[] | {key: .name, value: slicer}),
           (.dark[] | {key: ., value: button($mode == "Dark")}),
           (.light[] | {key: ., value: button($mode == "Light")})] | from_entries)}}) | from_entries)
      }
    }' <<<"$pages" | write_if_changed "${report_dir}/definition/bookmarks/${id}.bookmark.json" json
}

# Replace the Light/Dark selector with the Light/Dark buttons on every page
# (tooltip pages excepted): hide the Display Mode slicer, adding one where the
# page has none, add the two buttons where missing, and (re)write the two
# bookmarks so they cover every page.
# Args: <report_dir> <slicer_tpl> <dark_tpl> <light_tpl>
add_mode_buttons() {
  local report_dir="$1" slicer_tpl="$2" dark_tpl="$3" light_tpl="$4"
  local verb="Added"; [[ "$CHECK" == "true" ]] && verb="Would add"
  local dark_bm light_bm
  dark_bm="$(find_bookmark_id "$report_dir" "$DARK_BOOKMARK")"; dark_bm="${dark_bm:-$(new_id)}"
  light_bm="$(find_bookmark_id "$report_dir" "$LIGHT_BOOKMARK")"; light_bm="${light_bm:-$(new_id)}"

  local bw bh
  bw="$(jqr '.position.width' "$dark_tpl")"
  bh="$(jqr '.position.height' "$dark_tpl")"

  # Pages in report order.
  local -a page_ids=()
  local pages_meta="${report_dir}/definition/pages/pages.json" p
  if [[ -f "$pages_meta" ]]; then
    mapfile -t page_ids < <(jqr -r '.pageOrder[]?' "$pages_meta" | tr -d '\r')
  fi
  for p in "${report_dir}"/definition/pages/*/; do
    p="$(basename "$p")"
    printf '%s\n' "${page_ids[@]}" | grep -Fxq "$p" || page_ids+=("$p")
  done

  local all_pages="[]" page_id page_dir page_json visuals_dir page_name summary
  for page_id in "${page_ids[@]}"; do
    page_dir="${report_dir}/definition/pages/${page_id}"
    page_json="${page_dir}/page.json"
    [[ -f "$page_json" ]] || continue
    # Tooltip pages are too small for the buttons and are never navigated to.
    if jq -e '.type == "Tooltip" or .pageBinding.type == "Tooltip"' "$page_json" >/dev/null; then
      continue
    fi
    page_name="$(jqr -r '.displayName' "$page_json" | tr -d '\r')"
    visuals_dir="${page_dir}/visuals"

    # One line per visual: {name, file, kind, pos, hidden, filter, z}.
    mkdir -p "$visuals_dir"
    summary="$(find "$visuals_dir" -name visual.json -print0 | sort -z \
      | xargs -0 -r jq -c --arg dbm "$dark_bm" --arg lbm "$light_bm" "
          (${BUTTON_LINK_JQ}) as \$link
          | {name, file: input_filename, pos: .position, hidden: (.isHidden // false),
             filter: .filterConfig.filters[0].name,
             kind: (if (${MODE_SLICER_JQ}) then \"slicer\"
                    elif \$link == \$dbm then \"dark\" elif \$link == \$lbm then \"light\" else null end)}" \
      | tr -d '\r' | jq -s '.')"
    [[ -n "$summary" ]] || summary="[]"

    local z pw
    z="$(jqr '[.[].pos.z // 0] | max // 0' <<<"$summary")"
    pw="$(jqr '.width // 1280' "$page_json")"

    # Where the buttons go: on top of an existing button, else right-aligned
    # in the old slicer's spot, else the top-right corner.
    local anchor
    anchor="$(jqr -c --argjson bw "$bw" --argjson bh "$bh" --argjson pw "$pw" '
      (map(select(.kind == "dark" or .kind == "light")) | first | .pos | select(.) | {x, y})
      // (map(select(.kind == "slicer")) | first | .pos | select(.)
          | {x: (.x + .width - $bw), y: (.y + ((.height - $bh) / 2))})
      // {x: ($pw - $bw - 32), y: 32}' <<<"$summary")"

    # 1. The slicer: hide it, or add a hidden one.
    local slicer_count file
    slicer_count="$(jqr 'map(select(.kind == "slicer")) | length' <<<"$summary")"
    if [[ "$slicer_count" -eq 0 ]]; then
      local sid fid
      sid="$(new_id)"; z=$((z + 1))
      # The slicer only gets a filter (which the bookmarks name) if the copied one has one.
      fid=""; jq -e '.filterConfig.filters | length > 0' "$slicer_tpl" >/dev/null && fid="$(new_id)"
      jq --arg id "$sid" --arg fid "$fid" --argjson z "$z" --argjson pw "$pw" '
        .name = $id
        | .position.x = ($pw - .position.width - 32) | .position.y = 32
        | .position.z = $z | .position.tabOrder = $z
        | .isHidden = true
        | del(.parentGroupName)
        | if .filterConfig.filters then .filterConfig.filters |= map(.name = $fid) else . end
      ' "$slicer_tpl" | write_if_changed "${visuals_dir}/${sid}/visual.json" json
      summary="$(jqr -c --arg id "$sid" --arg fid "$fid" \
        '. + [{name: $id, kind: "slicer", filter: (if $fid == "" then null else $fid end)}]' <<<"$summary")"
      log_info "  ${verb} hidden Display Mode slicer to page '${page_name}'"
    else
      while IFS= read -r file; do
        jq '.isHidden = true' "$file" | write_if_changed "$file" json
      done < <(jqr -r '.[] | select(.kind == "slicer" and (.hidden | not)) | .file' <<<"$summary")
    fi

    # 2. The buttons. "Dark" is visible by default (Light is the default
    # mode); "Light" starts hidden.
    local kind tpl bm id
    for kind in dark light; do
      if [[ "$(jqr --arg k "$kind" 'map(select(.kind == $k)) | length' <<<"$summary")" -gt 0 ]]; then
        continue
      fi
      if [[ "$kind" == "dark" ]]; then tpl="$dark_tpl"; bm="$dark_bm"; else tpl="$light_tpl"; bm="$light_bm"; fi
      id="$(new_id)"; z=$((z + 1))
      jq --arg id "$id" --arg bm "$bm" --arg kind "$kind" --argjson z "$z" --argjson a "$anchor" '
        .name = $id
        | .position = {x: $a.x, y: $a.y, z: $z, height: .position.height, width: .position.width, tabOrder: $z}
        | .visual.visualContainerObjects.visualLink |= map(
            if .properties.bookmark then .properties.bookmark.expr.Literal.Value = "'"'"'\($bm)'"'"'" else . end)
        | del(.parentGroupName)
        | if $kind == "light" then .isHidden = true else del(.isHidden) end
      ' "$tpl" | write_if_changed "${visuals_dir}/${id}/visual.json" json
      summary="$(jqr -c --arg id "$id" --arg k "$kind" '. + [{name: $id, kind: $k}]' <<<"$summary")"
      log_info "  ${verb} '${kind^}' button to page '${page_name}'"
    done

    # Passed on stdin: as an argument it can exceed the Windows command-line limit.
    all_pages="$(printf '%s\n%s\n' "$all_pages" "$summary" | jqr -sc --arg page "$page_id" '
      .[1] as $s | .[0] + [{
        page: $page,
        slicers: [$s[] | select(.kind == "slicer") | {name, filter}],
        dark: [$s[] | select(.kind == "dark") | .name],
        light: [$s[] | select(.kind == "light") | .name]}]')"
  done

  [[ "$(jqr 'length' <<<"$all_pages")" -gt 0 ]] || return 0

  # 3. The bookmarks, and their entries in bookmarks.json.
  write_mode_bookmark "$report_dir" "$light_bm" "$LIGHT_BOOKMARK" "Light" "$all_pages"
  write_mode_bookmark "$report_dir" "$dark_bm" "$DARK_BOOKMARK" "Dark" "$all_pages"
  local meta="${report_dir}/definition/bookmarks/bookmarks.json"
  { if [[ -f "$meta" ]]; then cat "$meta"; else
      echo '{"$schema": "https://developer.microsoft.com/json-schemas/fabric/item/report/definition/bookmarksMetadata/1.0.0/schema.json", "items": []}'
    fi; } | jq --arg l "$light_bm" --arg d "$dark_bm" '
      reduce ($l, $d) as $id (.;
        if [.. | objects | .name? // empty] | index($id) then . else .items += [{name: $id}] end)
    ' | write_if_changed "$meta" json
  return 0
}

# --- Page background ---------------------------------------------------------
# A page's own background colour cannot be bound to a measure, so the page is
# covered with a shape whose fill is 'Colour Background', behind every visual.

# jq: true for a shape filled with the 'Colour Background' measure.
BACKGROUND_SHAPE_JQ='(.visual.visualType // "") == "shape"
  and ([.visual.objects.fill[]?.properties.fillColor.solid.color.expr.Measure
        | select(.Expression.SourceRef.Entity == "Theme Colours" and .Property == "Colour Background")] | length > 0)'

# jq (needs $pw, $ph): size a background shape to exactly the canvas, with no
# container padding (Power BI otherwise insets the fill from the page edges).
BACKGROUND_FIT_JQ='.position.x = 0 | .position.y = 0
  | .position.width = $pw | .position.height = $ph
  | .visual.visualContainerObjects.padding = [{properties:
      ({top: 0, bottom: 0, left: 0, right: 0} | map_values({expr: {Literal: {Value: "0D"}}}))}]'

# Add the template's background shape to every page (tooltip pages excepted)
# that is not already covered by a visible shape or image. It goes at the
# bottom (z 0); if a visual already sits there, every visual on the page moves
# up one layer (z and tab order) to make room. The shape fills the canvas with
# no padding; background shapes already on a page (a 'Colour Background' shape
# anchored at the top-left corner) are refitted the same way.
# Args: <report_dir> <background_shape_tpl> [page_id: only this page]
add_page_backgrounds() {
  local report_dir="$1" tpl="$2" only_page="${3:-}"
  local verb="Added"; [[ "$CHECK" == "true" ]] && verb="Would add"
  local page_dir page_json visuals_dir page_name pw ph summary id file
  for page_dir in "${report_dir}"/definition/pages/*/; do
    page_dir="${page_dir%/}"
    [[ -z "$only_page" || "$(basename "$page_dir")" == "$only_page" ]] || continue
    page_json="${page_dir}/page.json"
    [[ -f "$page_json" ]] || continue
    if jqr -e '.type == "Tooltip" or .pageBinding.type == "Tooltip"' "$page_json" >/dev/null; then
      continue
    fi
    page_name="$(jqr -r '.displayName' "$page_json")"
    pw="$(jqr '.width // 1280' "$page_json")"
    ph="$(jqr '.height // 720' "$page_json")"
    visuals_dir="${page_dir}/visuals"
    mkdir -p "$visuals_dir"

    # Refit existing background shapes to the canvas.
    while IFS= read -r -d '' file; do
      if jqr -e "(${BACKGROUND_SHAPE_JQ}) and .position != null
                 and .position.x <= 0 and .position.y <= 0" "$file" >/dev/null; then
        jq --argjson pw "$pw" --argjson ph "$ph" "$BACKGROUND_FIT_JQ" "$file" \
          | write_if_changed "$file" json
      fi
    done < <(find "$visuals_dir" -name visual.json -print0)

    # One line per visual: {file, z, covers}.
    summary="$(find "$visuals_dir" -name visual.json -print0 | sort -z \
      | xargs -0 -r jq -c --argjson pw "$pw" --argjson ph "$ph" '
          {file: input_filename, z: (.position.z // 0),
           covers: ((.isHidden // false | not)
                    and ((.visual.visualType // "") | IN("shape", "basicShape", "image"))
                    and .position != null
                    and .position.x <= 0 and .position.y <= 0
                    and .position.x + .position.width >= $pw
                    and .position.y + .position.height >= $ph)}' \
      | jqr -s '.')"
    [[ -n "$summary" ]] || summary="[]"
    [[ "$(jqr 'any(.[]; .covers)' <<<"$summary")" == "true" ]] && continue

    if [[ "$(jqr 'any(.[]; .z <= 0)' <<<"$summary")" == "true" ]]; then
      while IFS= read -r file; do
        jq '.position.z = ((.position.z // 0) + 1)
            | if .position.tabOrder != null then .position.tabOrder += 1 else . end' "$file" \
          | write_if_changed "$file" json
      done < <(jqr -r '.[].file' <<<"$summary")
    fi

    id="$(new_id)"
    jq --arg id "$id" --argjson pw "$pw" --argjson ph "$ph" '
      .name = $id
      | .position = {x: 0, y: 0, z: 0, width: $pw, height: $ph, tabOrder: 0}
      | del(.parentGroupName, .isHidden)
      | '"$BACKGROUND_FIT_JQ"'
    ' "$tpl" | write_if_changed "${visuals_dir}/${id}/visual.json" json
    log_info "  ${verb} background shape to page '${page_name}'"
  done
  return 0
}

# Echo {"<visualType>": [style entry]}: the Theme Colours-bound colours of one
# template visual per type (see style_entries in theme_colours.jq). Pages are
# read in page order, the new-types page last, so a visual laid out by hand
# wins over a raw copy. Args: <template_report_dir> <colours_json>
template_styles() {
  local template_report="$1" colours="$2" pages_dir="${1}/definition/pages" page_id page_json
  local -a ordered=() last=()
  while IFS= read -r page_id; do
    page_json="${pages_dir}/${page_id}/page.json"
    [[ -f "$page_json" ]] || continue
    if [[ "$(jqr -r '.displayName' "$page_json")" == "$NEW_TYPES_PAGE" ]]; then last+=("${pages_dir}/${page_id}")
    else ordered+=("${pages_dir}/${page_id}"); fi
  done < <(jqr -r '.pageOrder[]?' "${pages_dir}/pages.json")
  for page_id in "${ordered[@]}" "${last[@]}"; do
    find "${page_id}/visuals" -name visual.json -print0 2>/dev/null | sort -z \
      | xargs -0 -r -n1 jq -c --argjson colours "$colours" --argjson keep_literals false \
          --arg mode styles -f "$THEME_JQ" \
      || die "Failed to read the template's visual colours"
  done | jqr -s 'reduce .[] as $v ({}; if .[$v.type] == null and ($v.entries | length) > 0 then .[$v.type] = $v.entries else . end)'
}

# Echo the measure names in a Theme Colours table as a JSON array.
# Args: <theme_colours_tmdl>
model_colour_measures() {
  [[ -f "$1" ]] || { echo '[]'; return 0; }
  tr -d '\r' <"$1" | sed -nE "s/^[[:space:]]*measure '([^']+)'.*/\1/p" | jq -Rn '[inputs]'
}

# Bind every visual in the report to the Theme Colours measures, copying the
# template's colours for each visual type first.
# Args: <report_dir> <colours_json> <keep_literals> <styles_json>
sync_visuals() {
  local report_dir="$1" colours="$2" keep_literals="$3" styles="${4:-}" visual out
  [[ -n "$styles" ]] || styles='{}'
  while IFS= read -r -d '' visual; do
    out="$(jq --argjson colours "$colours" --argjson keep_literals "$keep_literals" \
      --argjson styles "$styles" -f "$THEME_JQ" "$visual")" || die "Failed to process ${visual}"
    printf '%s' "$out" | write_if_changed "$visual" json
  done < <(find "${report_dir}/definition/pages" -name visual.json -print0 2>/dev/null | sort -z)
}

# --- Visual types the template lacks -----------------------------------------
# The template is meant to hold one of every visual type the reports use, so
# its styling can be checked in both modes. A report visual whose type it lacks
# is copied onto the template's "New Visual Types" page (without its fields),
# each hard-coded colour the rules in theme_colours.jq leave unbound gets a
# per-type light/dark measure in the template's Theme Colours table (which
# step 1 then copies to every model), and an entry listing what is left to do
# is added to the template change log.

NEW_TYPES_PAGE="New Visual Types"
# Types with nothing to theme (see skipped_types in theme_colours.jq).
UNTHEMED_TYPES_JQ='["image", "textbox"]'

# A lineageTag for a new measure.
new_guid() {
  if command -v alloy >/dev/null 2>&1; then alloy uuid 2>/dev/null | tr -d '\r\n' && return 0; fi
  od -An -tx1 -N16 /dev/urandom | tr -d ' \n' \
    | sed -E 's/^(.{12}).(.{3}).(.{3})(.{12})$/\14\2a\3\4/; s/^(.{8})(.{4})(.{4})(.{4})(.{12})$/\1-\2-\3-\4-\5/'
}

# Echo the visual types used in <report_dir>, one per line.
report_visual_types() {
  find "${1}/definition/pages" -name visual.json -print0 2>/dev/null \
    | xargs -0 -r jq -r '.visual.visualType // empty' | tr -d '\r' | sort -u
}

# Echo the report's semantic model folder; fails for a report this script
# skips (bound byConnection, or its model is missing).
report_model_dir() {
  local report_dir="$1" model_path
  model_path="$(jq -r '.datasetReference.byPath.path // empty' "${report_dir}/definition.pbir" | tr -d '\r')"
  [[ -n "$model_path" ]] || return 1
  (cd "${report_dir}/${model_path}" 2>/dev/null && pwd)
}

# Echo the folder of the template page that new visual types are copied to,
# creating the page (a copy of the template's first page, without visuals) if
# it is missing. Args: <template_report_dir>
new_types_page() {
  local report_dir="$1" pages_dir="${1}/definition/pages" page first id
  for page in "${pages_dir}"/*/page.json; do
    [[ -f "$page" ]] || continue
    if [[ "$(jqr -r '.displayName' "$page")" == "$NEW_TYPES_PAGE" ]]; then dirname "$page"; return 0; fi
  done
  first="$(jqr -r '.pageOrder[0] // empty' "${pages_dir}/pages.json")"
  [[ -n "$first" && -f "${pages_dir}/${first}/page.json" ]] || die "Template has no first page to copy for '${NEW_TYPES_PAGE}'"
  id="$(new_id)"
  jq --arg id "$id" --arg dn "$NEW_TYPES_PAGE" '.name = $id | .displayName = $dn | del(.visibility)' \
    "${pages_dir}/${first}/page.json" | write_if_changed "${pages_dir}/${id}/page.json" json
  jq --arg id "$id" '.pageOrder += [$id]' "${pages_dir}/pages.json" | write_if_changed "${pages_dir}/pages.json" json
  log_info "  Added page '${NEW_TYPES_PAGE}' to the template"
  echo "${pages_dir}/${id}"
}

# Add the colour measures in <slots_json> ([{name, light, dark, basis}]) to
# the template's Theme Colours table, ahead of its first column or partition.
# Args: <theme_colours_tmdl> <visual_type> <source_report> <slots_json>
add_slot_measures() {
  local tmdl="$1" type="$2" source="$3" slots="$4" blocks
  blocks="$(jqr -r --arg type "$type" --arg src "$source" --arg q "'" '.[] | [
      "\t/// Hex colour for \(.object).\(.property) on \($type) visuals in the selected display mode. Added by apply_theme_colours.sh from \($q)\($src)\($q). Dark value: \(.basis).",
      "\tmeasure \($q)\(.name)\($q) = IF ( [Display Mode Selected] = \"Dark\", \"\(.dark)\", \"\(.light)\" )",
      "\t\tdisplayFolder: Colours\\\($type)",
      "\t\tlineageTag: @GUID@",
      ""] | join("\n")' <<<"$slots")"
  while [[ "$blocks" == *"@GUID@"* ]]; do blocks="${blocks/@GUID@/$(new_guid)}"; done
  # Passed through the environment: awk -v would interpret the backslashes.
  tr -d '\r' <"$tmdl" | BLOCKS="$blocks" awk '
    BEGIN { blocks = ENVIRON["BLOCKS"] }
    !done && /^\t(column|partition) / { printf "%s\n\n", blocks; done = 1 }
    { print }
    END { if (!done) printf "\n%s", blocks }
  ' | write_if_changed "$tmdl" text
}

# Copy <visual> onto the template's new-types page: its fields, filters and
# any formatting that reads the report's own model are left out, so it renders
# (empty) against the template model. Echoes the new visual's name.
# Args: <template_report_dir> <visual> <source_report> <colours_json>
copy_visual_to_template() {
  local template_report="$1" visual="$2" source="$3" colours="$4" page_dir pw id layout
  page_dir="$(new_types_page "$template_report")"
  # --check writes nothing, so a page it would add is not there to copy onto.
  if [[ ! -f "${page_dir}/page.json" ]]; then echo "(not copied: --check)"; return 0; fi
  pw="$(jqr '.width // 1280' "${page_dir}/page.json")"
  mkdir -p "${page_dir}/visuals"
  # Next free cell in a grid of 560x360 cells, below the Light/Dark buttons.
  layout="$(find "${page_dir}/visuals" -name visual.json -print0 \
    | xargs -0 -r jq -c '{z: (.position.z // 0),
        cell: (((.visual.visualType // "") | IN("actionButton", "shape")) or (.isHidden // false) | not)}' \
    | jqr -sc --argjson pw "$pw" '
        ([((($pw - 40) / 600) | floor), 1] | max) as $cols
        | (map(select(.cell)) | length) as $n
        | {x: (40 + ($n % $cols) * 600), y: (120 + (($n / $cols) | floor) * 400), z: ((map(.z) | max // 0) + 1)}')"
  id="$(new_id)"
  jq --arg id "$id" --arg src "$source" --arg q "'" --argjson p "$layout" '
    def own_model: [.. | objects | .Entity? // empty] | all(IN("Theme Colours", "Display Mode"));
    def keep_own_model: if type == "object" then map_values(
        if type == "array" then map(if (.properties | type) == "object"
            then .properties |= with_entries(select(.value | own_model)) else . end)
          | map(select(.properties != {})) else . end) else . end;
    .name = $id
    | .position = {x: $p.x, y: $p.y, z: $p.z, width: 560, height: 360, tabOrder: $p.z}
    | del(.parentGroupName, .isHidden, .filterConfig, .visual.query)
    | .visual.objects |= keep_own_model
    | .visual.visualContainerObjects |= keep_own_model
    | .visual.visualType as $type
    | .visual.visualContainerObjects.title = (
        (.visual.visualContainerObjects.title // [{properties: {}}]) | .[0].properties += {
          show: {expr: {Literal: {Value: "true"}}},
          text: {expr: {Literal: {Value: "\($q)\($type) (from \($src | gsub($q; $q + $q)))\($q)"}}}})
    | if .visual.objects == {} then del(.visual.objects) else . end
  ' "$visual" \
    | jq --argjson colours "$colours" --argjson keep_literals false -f "$THEME_JQ" \
    | write_if_changed "${page_dir}/visuals/${id}/visual.json" json
  echo "$id"
}

# Append an entry to the template change log. In --check mode, only warn.
# Args: <log_file> <template> <type> <instances_json> <visual_id> <slots_json>
log_template_change() {
  local log_file="$1" template="$2" type="$3" instances="$4" visual_id="$5" slots="$6" entry
  entry="$(jqr -rn --arg tpl "$template" --arg type "$type" --arg vid "$visual_id" \
      --arg page "$NEW_TYPES_PAGE" --arg date "$(date +%Y-%m-%d)" \
      --argjson inst "$instances" --argjson slots "$slots" '
    ($inst[0]) as $first
    | ($inst | map(.report) | unique) as $reports
    | [
      "## \($date): `\($type)` added to the template",
      "",
      "Found in \($reports | map("`\(.)`") | join(", ")) (\($inst | length) visual(s)). Copied from `\($first.report)`, page `\($first.page)`, to the `\($tpl)` page `\($page)` as visual `\($vid)`, without its fields, filters or any formatting that read the report model.",
      "",
      (if ($slots | length) > 0 then
        "New colour measures in `\($tpl)` `Theme Colours` (copied to every report model on the next run):",
        "",
        "| Measure | Light | Dark | Dark value |",
        "| --- | --- | --- | --- |",
        ($slots[] | "| `\(.name)` | `\(.light)` | `\(.dark)` | \(.basis) |"),
        ""
       else
        "No new colour measures: the existing rules bind every colour this visual sets, or it sets none.",
        ""
       end),
      "To do in the template:",
      "",
      "- [ ] Bind the visual on `\($page)` to fields in the `\($tpl)` model so it shows data.",
      (if ($slots | map(select(.basis | startswith("guessed"))) | length) > 0
       then "- [ ] Check the guessed dark values above in dark mode and correct them in `Theme Colours`." else empty end),
      "- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `\($type)` in `scripts/lib/theme_colours.jq`.",
      "- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).",
      ""
    ] | join("\n")')"
  if [[ "$CHECK" == "true" ]]; then
    log_warn "Would log '${type}' in ${log_file#"${FABRIC_REPO_ROOT}/"}"
    return 0
  fi
  if [[ ! -f "$log_file" ]]; then
    mkdir -p "$(dirname "$log_file")"
    printf '%s\n\n%s\n' "# Theme template changes" \
      "Visual types that \`scripts/apply_theme_colours.sh\` found in a report but not in the template, and what is left to do for each. Newest first." >"$log_file"
  fi
  # Newest entry first, under the file's intro.
  ENTRY="$entry" awk '
    BEGIN { entry = ENVIRON["ENTRY"] }
    !done && /^## / { printf "%s\n", entry; done = 1 }
    { print }
    END { if (!done) printf "\n%s\n", entry }
  ' <(tr -d '\r' <"$log_file") >"${log_file}.tmp" && mv "${log_file}.tmp" "$log_file"
  log_warn "  Template needs attention for '${type}': see ${log_file#"${FABRIC_REPO_ROOT}/"}"
}

# Add each visual type that the in-scope reports use but the template lacks to
# the template: a copy of the visual, per-type colour measures and a log entry.
# Echoes the number of types added.
# Args: <source_dir> <template> <colours_json> <log_file> <reports...>
add_new_visual_types() {
  local source_dir="$1" template="$2" colours="$3" log_file="$4"; shift 4
  local template_report="${source_dir}/${template}.Report"
  local template_tmdl="${source_dir}/${template}.SemanticModel/definition/tables/Theme Colours.tmdl"
  local known instances="[]" report_dir name
  known="$(report_visual_types "$template_report" | jqr -Rsc 'split("\n") | map(select(. != ""))')"

  # Every visual, in the reports this run themes, whose type the template lacks.
  for report_dir in "$@"; do
    name="$(basename "$report_dir" .Report)"
    report_model_dir "$report_dir" >/dev/null || continue
    instances="$(printf '%s\n' "$instances"; find "${report_dir}/definition/pages" -name visual.json -print0 2>/dev/null | sort -z \
      | xargs -0 -r jq -c --arg r "$name" --argjson known "$known" --argjson skip "$UNTHEMED_TYPES_JQ" '
          select(.visual.visualType != null and (.visual.visualType as $t | ($known + $skip) | index($t) | not))
          | {report: $r, type: .visual.visualType, file: input_filename}')"
    instances="$(jqr -sc '.[0] + .[1:]' <<<"$instances")"
  done

  local added=0 type type_instances first slots visual_id source page_json
  while IFS= read -r type; do
    [[ -n "$type" ]] || continue
    type_instances="$(jqr -c --arg t "$type" 'map(select(.type == $t))' <<<"$instances")"
    first="$(jqr -r '.[0].file' <<<"$type_instances")"
    source="$(jqr -r '.[0].report' <<<"$type_instances")"
    log_info "Visual type '${type}' is not in the template (first seen in '${source}')"

    # Page names, for the log.
    type_instances="$(jqr -c '.[]' <<<"$type_instances" | while IFS= read -r inst; do
        page_json="$(dirname "$(dirname "$(dirname "$(jqr -r '.file' <<<"$inst")")")")/page.json"
        jqr -c --arg p "$(jqr -r '.displayName // "?"' "$page_json")" '. + {page: $p}' <<<"$inst"
      done | jqr -sc '.')"

    # Unbound hard-coded colours across every instance; the first value seen wins.
    slots="$(jqr -r '.[].file' <<<"$type_instances" | while IFS= read -r f; do
        jq -c --argjson colours "$colours" --argjson keep_literals false --arg mode slots -f "$THEME_JQ" "$f"
      done | jqr -sc --argjson colours "$colours" 'add // [] | unique_by(.name) | map(select($colours[.name] == null))')"

    if [[ "$(jqr 'length' <<<"$slots")" -gt 0 ]]; then
      add_slot_measures "$template_tmdl" "$type" "$source" "$slots"
      while IFS= read -r m; do log_info "  Added colour measure '${m}' to the template"; done < <(jqr -r '.[].name' <<<"$slots")
      colours="$(jqr -c --argjson s "$slots" '. + ($s | map({key: .name, value: {light, dark}}) | from_entries)' <<<"$colours")"
    fi

    visual_id="$(copy_visual_to_template "$template_report" "$first" "$source" "$colours")"
    log_info "  Copied a '${type}' visual to the template page '${NEW_TYPES_PAGE}'"
    log_template_change "$log_file" "$template" "$type" "$type_instances" "$visual_id" "$slots"
    added=$((added + 1))
  done < <(jqr -r 'map(.type) | unique | .[]' <<<"$instances")
  echo "$added"
}

main() {
  local source_dir="" template="BT Theme" keep_literals="false" add_toggle="true"
  local buttons_from="" add_background="true" add_new_types="true"
  local template_log="${FABRIC_REPO_ROOT}/docs/theme-template-changes.md"
  local -a only_reports=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --no-new-types) add_new_types="false"; shift ;;
      --template-log) template_log="${2:-}"; shift 2 ;;
      --source) source_dir="${2:-}"; shift 2 ;;
      --template) template="${2:-}"; shift 2 ;;
      --report) only_reports+=("${2:-}"); shift 2 ;;
      --keep-literals) keep_literals="true"; shift ;;
      --buttons-from) buttons_from="${2:-}"; shift 2 ;;
      --no-toggle) add_toggle="false"; shift ;;
      --no-background) add_background="false"; shift ;;
      --check) CHECK="true"; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown argument: $1" ;;
    esac
  done

  command -v jq >/dev/null || die "jq is required"
  source_dir="${source_dir:-${FABRIC_REPO_ROOT}/fabric}"
  source_dir="$(cd "$source_dir" && pwd)"

  local template_report="${source_dir}/${template}.Report"
  local template_model="${source_dir}/${template}.SemanticModel"
  local template_tmdl="${template_model}/definition/tables/Theme Colours.tmdl"
  [[ -d "$template_report" ]] || die "Template report not found: ${template_report}"
  [[ -f "$template_tmdl" ]] || die "Template model has no 'Theme Colours' table: ${template_tmdl}"

  local colours
  colours="$(read_colours "$template_tmdl")"
  [[ "$(jq 'length' <<<"$colours")" -gt 0 ]] || die "No colour measures found in ${template_tmdl}"
  log_info "Loaded $(jq 'length' <<<"$colours") colour measures from '${template}'"

  local mode_tpls="" slicer_tpl="" dark_tpl="" light_tpl=""
  if [[ "$add_toggle" == "true" ]]; then
    buttons_from="${buttons_from:-$template}"
    local buttons_report="${source_dir}/${buttons_from}.Report"
    [[ -d "$buttons_report" ]] || die "Report to copy the Light/Dark buttons from not found: ${buttons_report}"
    mode_tpls="$(find_mode_templates "$buttons_report")" \
      || die "Cannot copy the Light/Dark buttons from '${buttons_from}'"
    IFS=$'\t' read -r slicer_tpl dark_tpl light_tpl <<<"$mode_tpls"
    log_info "Copying the Light/Dark buttons from '${buttons_from}'"
  fi

  local background_tpl=""
  if [[ "$add_background" == "true" ]]; then
    background_tpl="$(find_visual "$template_report" "$BACKGROUND_SHAPE_JQ")" \
      || die "Template has no shape filled with 'Colour Background' to copy as the page background (use --no-background to skip)"
  fi

  # The reports this run covers, in name order.
  local report_dir name
  local -a reports=()
  for report_dir in "${source_dir}"/*.Report; do
    [[ -d "$report_dir" ]] || continue
    name="$(basename "$report_dir" .Report)"
    if [[ ${#only_reports[@]} -gt 0 ]] && ! printf '%s\n' "${only_reports[@]}" | grep -Fxq "$name"; then
      continue
    fi
    reports+=("$report_dir")
  done

  # Visual types the template lacks go into the template first, so their new
  # colour measures reach every report model below.
  if [[ "$add_new_types" == "true" ]]; then
    local -a others=() new_types
    for report_dir in "${reports[@]}"; do
      [[ "$(basename "$report_dir" .Report)" == "$template" ]] || others+=("$report_dir")
    done
    new_types="$(add_new_visual_types "$source_dir" "$template" "$colours" "$template_log" "${others[@]}")"
    if [[ "$new_types" -gt 0 && "$CHECK" != "true" ]]; then
      colours="$(read_colours "$template_tmdl")"
      log_info "Added ${new_types} visual type(s) to '${template}'; now $(jq 'length' <<<"$colours") colour measures"
      # Only the new page: the template's own pages are left as designed.
      [[ "$add_background" == "true" ]] && add_page_backgrounds "$template_report" "$background_tpl" \
        "$(basename "$(new_types_page "$template_report")")"
      # The template gets its Light/Dark buttons in the loop below, unless
      # --report leaves it out.
      if [[ "$add_toggle" == "true" ]] && ! printf '%s\n' "${reports[@]}" | grep -Fxq "$template_report"; then
        add_mode_buttons "$template_report" "$slicer_tpl" "$dark_tpl" "$light_tpl"
      fi
    fi
  fi

  # Read after new types are added, so their copies count as template visuals.
  local styles
  styles="$(template_styles "$template_report" "$colours")" || die "Cannot read the template's visual colours"
  log_info "Copying template colours for $(jq 'length' <<<"$styles") visual type(s): $(jqr -r 'keys | join(", ")' <<<"$styles")"

  local pbir model_path model_dir processed=0 report_styles
  for report_dir in "${reports[@]}"; do
    name="$(basename "$report_dir" .Report)"
    # The template is the source of truth for colours and theme; it only
    # gets the Light/Dark buttons.
    if [[ "$name" == "$template" ]]; then
      if [[ "$add_toggle" == "true" ]]; then
        log_info "Report '${name}' (template: Light/Dark buttons only)"
        add_mode_buttons "$report_dir" "$slicer_tpl" "$dark_tpl" "$light_tpl"
      fi
      continue
    fi

    log_info "Report '${name}'"
    pbir="${report_dir}/definition.pbir"
    model_path="$(jq -r '.datasetReference.byPath.path // empty' "$pbir" | tr -d '\r')"
    if [[ -z "$model_path" ]]; then
      log_warn "  Bound to a model outside this repo (byConnection); cannot add the Theme Colours tables. Skipping."
      continue
    fi
    model_dir="$(cd "${report_dir}/${model_path}" 2>/dev/null && pwd)" \
      || { log_warn "  Semantic model '${model_path}' not found. Skipping."; continue; }

    sync_model "$model_dir" "$template_model" || continue
    sync_theme "$report_dir" "$template_report"
    [[ "$add_background" == "true" ]] && add_page_backgrounds "$report_dir" "$background_tpl"
    [[ "$add_toggle" == "true" ]] && add_mode_buttons "$report_dir" "$slicer_tpl" "$dark_tpl" "$light_tpl"
    # Only colours whose measures this report's model has.
    report_styles="$(jq -c --argjson have "$(model_colour_measures "${model_dir}/definition/tables/Theme Colours.tmdl")" \
      'map_values(map(select((.measures - $have) == [])))' <<<"$styles")"
    sync_visuals "$report_dir" "$colours" "$keep_literals" "$report_styles"
    processed=$((processed + 1))
  done

  log_info "Processed ${processed} report(s)"
  local pending
  pending="$(pending_count)"
  if [[ "$CHECK" == "true" && "$pending" -gt 0 ]]; then
    die "${pending} file(s) need Theme Colours formatting. Run scripts/apply_theme_colours.sh and commit the result."
  fi
  [[ "$pending" -eq 0 ]] && log_info "All reports already use Theme Colours"
  return 0
}

main "$@"
