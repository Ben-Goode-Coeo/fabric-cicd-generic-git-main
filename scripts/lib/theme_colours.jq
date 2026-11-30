# Binds a PBIR visual.json to the 'Theme Colours' measure table so the visual
# follows the light/dark Display Mode toggle. Used by apply_theme_colours.sh.
#
# Arguments (passed with --argjson):
#   $colours        {"Colour Text": {"light": "#2A2A2A", "dark": "#F7F7F7"}, ...}
#                   parsed from the template's 'Theme Colours' table.
#   $keep_literals  true to leave hard-coded hex colours untouched.
#
# A colour that already has a source other than a hard-coded hex value (a
# measure, a rule, a gradient) is treated as deliberate and left alone.
# Otherwise:
#   - an unset colour on a data visual gets the Theme Colours role for that
#     property (background -> Colour Surface, axis labels -> Colour Muted Text...);
#   - a hard-coded hex colour (unless $keep_literals) is bound to the Theme
#     Colours measure whose light or dark value is nearest to it, among the
#     measures suited to that property (fills, text or lines). A purple button
#     stays Brand, a red one stays Negative, a near-white card becomes Surface.
# Buttons, shapes and navigators are laid out by hand: only their hard-coded
# colours are rebound, and text sitting on a strongly coloured fill (Brand,
# Accent or a status colour) keeps its colour so it stays readable.

def tc_measure($name):
  {Measure: {Expression: {SourceRef: {Entity: "Theme Colours"}}, Property: $name}};

# Colour bound directly to a Theme Colours measure (field-value formatting).
def by_measure($name): {solid: {color: {expr: tc_measure($name)}}};

# Colour picked by a rule on [Display Mode Index]. Needed where Power BI does
# not accept a colour measure, e.g. the new card and button slicer visuals.
def by_rule($name):
  if $colours[$name] == null then error("Theme Colours has no measure named '\($name)'") else . end
  | def case($index; $hex):
      {Condition: {Comparison: {ComparisonKind: 0,
                                Left: tc_measure("Display Mode Index"),
                                Right: {Literal: {Value: "\($index)L"}}}},
       Value: {Literal: {Value: "'\($hex)'"}}};
    {solid: {color: {expr: {Conditional: {Cases: [
      case(1; $colours[$name].dark),
      case(0; $colours[$name].light)
    ]}}}}};

def colour($name; $how): if $how == "rule" then by_rule($name) else by_measure($name) end;

# --- Matching hard-coded colours to the palette ------------------------------

# "'#A1B2C3'" -> [161, 178, 195]; null when not a 6-digit hex colour.
def rgb:
  (ltrimstr("'") | rtrimstr("'") | ascii_upcase) as $h
  | if ($h | test("^#[0-9A-F]{6}$")) | not then null
    else [1, 3, 5] | map($h[.:.+2] | explode | map(if . >= 65 then . - 55 else . - 48 end) | .[0] * 16 + .[1])
    end;

# Weighted RGB distance; close enough to perceptual for picking a palette slot.
def distance($a; $b): 2 * ($a[0] - $b[0]) * ($a[0] - $b[0]) + 4 * ($a[1] - $b[1]) * ($a[1] - $b[1]) + 3 * ($a[2] - $b[2]) * ($a[2] - $b[2]);

def status_roles: ["Colour Positive", "Colour Negative", "Colour Warning", "Colour Neutral"];
def strong_roles: ["Colour Brand", "Colour Accent", "Colour Positive", "Colour Negative", "Colour Warning"];
def roles($kind):
  (if $kind == "text" then ["Colour Text", "Colour Muted Text"]
   elif $kind == "line" then ["Colour Border", "Colour Gridline"]
   else ["Colour Background", "Colour Surface", "Colour Surface Alt"] end)
  + ["Colour Brand", "Colour Accent"] + status_roles
  # Header Band shares Brand's light value; listed last so ties go to Brand.
  + (if $kind == "fill" then ["Colour Header Band"] else [] end)
  | map(select($colours[.] != null));

# The measure, among those suited to $kind, whose light or dark value is nearest $hex.
def nearest($kind; $hex):
  ($hex | rgb) as $c
  | roles($kind)
  | map({name: ., d: ([$colours[.].light, $colours[.].dark] | map("'\(.)'" | rgb | distance(.; $c)) | min)})
  | min_by(.d).name;

# The literal hex value of a colour property, or null.
def literal_hex: if type == "object" and (.solid.color.expr | type) == "object" and (.solid.color.expr | keys) == ["Literal"]
  then .solid.color.expr.Literal.Value | (if rgb != null then . else null end) else null end;

# What a colour property paints: "text", "line" or "fill".
def kind_of($object; $prop):
  if ($prop | test("font|label|title|text"; "i"))
     or (($object | test("label|title|text|legend|header"; "i")) and $prop == "color") then "text"
  elif ($prop | test("line|outline|border|grid"; "i")) or ($object | test("border|outline|grid|accentBar|line"; "i")) then "line"
  else "fill" end;

# Rebind every hard-coded colour in .visual[$group][<object>] for each of $objects.
# Text colours in an entry whose selector is in $keep_text_sels are left alone.
def rebind_literals($group; $objects; $how; $keep_text_sels):
  if $keep_literals then . else
    reduce $objects[] as $o (.;
      if (.visual[$group][$o] | type) != "array" then . else
        .visual[$group][$o] |= map(
          (.selector.id // "default") as $sel
          | if (.properties | type) != "object" then . else
              .properties |= with_entries(
                (.value | literal_hex) as $hex
                | kind_of($o; .key) as $kind
                | if $hex == null or ($kind == "text" and ($keep_text_sels | index($sel))) then .
                  else .value = colour(nearest($kind; $hex); $how) end)
            end)
      end)
  end;

# --- Filling unset colours with their role ----------------------------------

# Set <group>.<object>[selector].properties.<prop> = $value when it is unset.
# $selector is null for container objects and axis objects (no selector key).
def bind($group; $object; $selector; $prop; $value):
  (.visual[$group][$object] // []) as $entries
  | ($entries | map((.selector // null) == $selector) | index(true)) as $i
  | if $i == null then
      .visual[$group][$object] = $entries + [
        {properties: {($prop): $value}} + (if $selector == null then {} else {selector: $selector} end)
      ]
    elif $entries[$i].properties[$prop] == null then
      .visual[$group][$object][$i].properties[$prop] = $value
    else . end;

def container($object; $prop; $value): bind("visualContainerObjects"; $object; null; $prop; $value);
def object($object; $prop; $value): bind("objects"; $object; null; $prop; $value);

def all_series: {data: [{dataViewWildcard: {matchingOption: 1}}]};
def default_sel: {id: "default"};

def chart_types: [
  "barChart", "clusteredBarChart", "stackedBarChart", "hundredPercentStackedBarChart",
  "columnChart", "clusteredColumnChart", "stackedColumnChart", "hundredPercentStackedColumnChart",
  "lineChart", "areaChart", "stackedAreaChart", "hundredPercentStackedAreaChart",
  "lineClusteredColumnComboChart", "lineStackedColumnComboChart", "ribbonChart",
  "waterfallChart", "scatterChart"
];

# Text boxes keep their colours inside the text runs, which cannot be bound to
# a measure; images have none.
def skipped_types: ["image", "textbox"];
# Laid out by hand: only hard-coded colours are rebound.
def hand_styled_types: ["shape", "basicShape", "actionButton", "pageNavigator", "bookmarkNavigator"];
def container_objects: ["background", "border", "title", "subTitle"];

def projections($role): [.visual.query.queryState[$role].projections[]?];

# The Mode toggle (anything slicing on 'Display Mode') is styled by design.
def is_mode_toggle: [.visual.query.queryState[]?.projections[]?.field.Column.Expression.SourceRef.Entity] | index("Display Mode");

# Selector ids of a button's fill states that use a strong colour (Brand,
# Accent, status). Text in those states keeps its own colour; a state with no
# fill of its own takes the default state's.
def strong_fill_sels:
  [.visual.objects.fill[]? | select(.properties.fillColor != null)
   | {sel: (.selector.id // "default"),
      role: (.properties.fillColor | (literal_hex as $h | if $h then nearest("fill"; $h) else .solid.color.expr.Measure.Property? end))}]
  as $fills
  | ($fills | map(select(.role as $r | strong_roles | index($r)) | .sel)) as $strong
  | $strong + (if ($strong | index("default")) then
      [.visual.objects.text[]? | (.selector.id // "default") as $s
       | select(($fills | map(.sel) | index($s)) | not) | $s]
    else [] end)
  | unique;

if .visual == null or (.visual.visualType as $t | skipped_types | index($t)) or is_mode_toggle then .
elif (.visual.visualType as $t | hand_styled_types | index($t)) then
  strong_fill_sels as $keep
  | rebind_literals("visualContainerObjects"; container_objects; "measure"; [])
  | rebind_literals("objects"; ["fill", "outline", "line", "text", "icon"]; "measure"; $keep)
else
  .visual.visualType as $type

  # Every data visual: container background, border, title and subtitle.
  | rebind_literals("visualContainerObjects"; container_objects; "measure"; [])
  | container("background"; "color"; by_measure("Colour Surface"))
  | container("border"; "color"; by_measure("Colour Border"))
  | container("title"; "fontColor"; by_measure("Colour Text"))
  | container("subTitle"; "fontColor"; by_measure("Colour Muted Text"))

  | if (chart_types | index($type)) then
      # Series colours (dataPoint) are a categorical palette: matching each to
      # the nearest theme colour would merge them, so they are not rebound.
      rebind_literals("objects"; ["categoryAxis", "valueAxis", "legend", "labels"]; "measure"; [])
      | object("categoryAxis"; "labelColor"; by_measure("Colour Muted Text"))
      | object("categoryAxis"; "titleColor"; by_measure("Colour Muted Text"))
      | object("valueAxis"; "labelColor"; by_measure("Colour Muted Text"))
      | object("valueAxis"; "titleColor"; by_measure("Colour Muted Text"))
      | object("valueAxis"; "gridlineColor"; by_measure("Colour Gridline"))
      | object("legend"; "labelColor"; by_measure("Colour Text"))
      | bind("objects"; "labels"; all_series; "color"; by_measure("Colour Text"))
      # A single colour for every data point only makes sense for one series.
      | if (projections("Series") | length) == 0 and (projections("Y") | length) <= 1
        then bind("objects"; "dataPoint"; all_series; "fill"; by_measure("Colour Brand"))
        else . end

    elif $type == "cardVisual" then
      rebind_literals("objects"; ["value", "label", "fillCustom", "accentBar", "outline", "cardCalloutArea"]; "rule"; [])
      | bind("objects"; "value"; default_sel; "fontColor"; by_rule("Colour Text"))
      | bind("objects"; "label"; default_sel; "fontColor"; by_rule("Colour Muted Text"))
      | bind("objects"; "fillCustom"; default_sel; "fillColor"; by_rule("Colour Surface"))
      | bind("objects"; "accentBar"; default_sel; "color"; by_rule("Colour Brand"))

    elif $type == "advancedSlicerVisual" then
      rebind_literals("objects"; ["value", "label", "fillCustom", "outline"]; "rule"; [])
      | bind("objects"; "value"; default_sel; "fontColor"; by_rule("Colour Text"))
      | bind("objects"; "label"; default_sel; "fontColor"; by_rule("Colour Muted Text"))
      | bind("objects"; "fillCustom"; default_sel; "fillColor"; by_rule("Colour Surface Alt"))

    elif $type == "card" then
      rebind_literals("objects"; ["labels", "categoryLabels"]; "measure"; [])
      | object("labels"; "color"; by_measure("Colour Text"))
      | object("categoryLabels"; "color"; by_measure("Colour Muted Text"))

    elif $type == "pivotTable" or $type == "tableEx" then
      # Cell colours are set per value field, as Power BI does.
      rebind_literals("objects"; ["values"]; "measure"; [])
      | reduce (projections("Values")[].queryRef) as $ref (.;
          {data: [{dataViewWildcard: {matchingOption: 0}}], metadata: $ref} as $sel
          | bind("objects"; "values"; $sel; "backColor"; by_measure("Colour Surface"))
          | bind("objects"; "values"; $sel; "fontColor"; by_measure("Colour Text")))

    else . end
end
