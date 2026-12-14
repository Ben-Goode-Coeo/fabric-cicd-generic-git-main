# Theme template changes

Visual types that `scripts/apply_theme_colours.sh` found in a report but not in the template, and what is left to do for each. Newest first.

## 2026-12-14: `advancedSlicerVisual` added to the template

Found in `My Performance` (3 visual(s)). Copied from `My Performance`, page `At a glance`, to the `BT Theme` page `New Visual Types` as visual `21e862dd7c1cdab61e9c`, without its fields, filters or any formatting that read the report model.

No new colour measures: the existing rules bind every colour this visual sets, or it sets none.

To do in the template:

- [ ] Bind the visual on `New Visual Types` to fields in the `BT Theme` model so it shows data.
- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `advancedSlicerVisual` in `scripts/lib/theme_colours.jq`.
- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).
## 2026-12-01: `scatterChart` added to the template

Found in `RPT-CallData`, `RPT-CallData-OG`, `RPT-CallData-WithGap` (4 visual(s)). Copied from `RPT-CallData-OG`, page `Page 1`, to the `BT Theme` page `New Visual Types` as visual `6d20ac2ce8e7a24b189c`, without its fields, filters or any formatting that read the report model.

No new colour measures: the existing rules bind every colour this visual sets, or it sets none.

To do in the template:

- [ ] Bind the visual on `New Visual Types` to fields in the `BT Theme` model so it shows data.
- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `scatterChart` in `scripts/lib/theme_colours.jq`.
- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).
