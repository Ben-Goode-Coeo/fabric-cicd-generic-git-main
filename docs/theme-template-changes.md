# Theme template changes

Visual types that `scripts/apply_theme_colours.sh` found in a report but not in the template, and what is left to do for each. Newest first.

## 2026-12-17: `multiRowCard` added to the template

Found in `rpt-Calls-withSemanticView` (2 visual(s)). Copied from `rpt-Calls-withSemanticView`, page `Page 1`, to the `BT Theme` page `New Visual Types` as visual `676c56980f4a53203a29`, without its fields, filters or any formatting that read the report model.

No new colour measures: the existing rules bind every colour this visual sets, or it sets none.

To do in the template:

- [ ] Bind the visual on `New Visual Types` to fields in the `BT Theme` model so it shows data.
- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `multiRowCard` in `scripts/lib/theme_colours.jq`.
- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).
## 2026-12-17: `clusteredBarChart` added to the template

Found in `rpt-Calls-withSemanticView` (4 visual(s)). Copied from `rpt-Calls-withSemanticView`, page `Page 1`, to the `BT Theme` page `New Visual Types` as visual `6fd23d77afeab8306747`, without its fields, filters or any formatting that read the report model.

No new colour measures: the existing rules bind every colour this visual sets, or it sets none.

To do in the template:

- [ ] Bind the visual on `New Visual Types` to fields in the `BT Theme` model so it shows data.
- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `clusteredBarChart` in `scripts/lib/theme_colours.jq`.
- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).
## 2026-12-15: `tableEx` added to the template

Found in `My Performance 02` (3 visual(s)). Copied from `My Performance 02`, page `Page 2`, to the `BT Theme` page `New Visual Types` as visual `5e1eb19673adc537df3f`, without its fields, filters or any formatting that read the report model.

No new colour measures: the existing rules bind every colour this visual sets, or it sets none.

To do in the template:

- [ ] Bind the visual on `New Visual Types` to fields in the `BT Theme` model so it shows data.
- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `tableEx` in `scripts/lib/theme_colours.jq`.
- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).
## 2026-12-15: `lineChart` added to the template

Found in `My Performance 02`, `My Performance 03` (12 visual(s)). Copied from `My Performance 02`, page `Understand Sentiment XP`, to the `BT Theme` page `New Visual Types` as visual `1bfd42766078ea9e48f8`, without its fields, filters or any formatting that read the report model.

New colour measures in `BT Theme` `Theme Colours` (copied to every report model on the next run):

| Measure | Light | Dark | Dark value |
| --- | --- | --- | --- |
| `Colour Line Chart Line Styles Marker Color` | `#8B3DFF` | `#4E00C2` | guessed: same hue, lightness mirrored |
| `Colour Line Chart Line Styles Stroke Color` | `#8B3DFF` | `#4E00C2` | guessed: same hue, lightness mirrored |

To do in the template:

- [ ] Bind the visual on `New Visual Types` to fields in the `BT Theme` model so it shows data.
- [ ] Check the guessed dark values above in dark mode and correct them in `Theme Colours`.
- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `lineChart` in `scripts/lib/theme_colours.jq`.
- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).
## 2026-12-15: `aiNarratives` added to the template

Found in `My Performance 02`, `My Performance 03` (4 visual(s)). Copied from `My Performance 02`, page `Understand Inbound AHT`, to the `BT Theme` page `New Visual Types` as visual `7f662c9013c3add829d4`, without its fields, filters or any formatting that read the report model.

No new colour measures: the existing rules bind every colour this visual sets, or it sets none.

To do in the template:

- [ ] Bind the visual on `New Visual Types` to fields in the `BT Theme` model so it shows data.
- [ ] Check the visual in both modes. Colours it leaves at their defaults do not follow the mode: set them in the template, or add a rule for `aiNarratives` in `scripts/lib/theme_colours.jq`.
- [ ] Move the visual to a suitable template page and lay it out (the script only needs the type to be somewhere in the template).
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
