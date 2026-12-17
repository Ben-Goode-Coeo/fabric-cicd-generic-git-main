# Fabric CI/CD for Generic Git Providers

This sample implements a CI/CD workflow for Microsoft Fabric using the [Bulk Export and Import Item Definition APIs](https://learn.microsoft.com/rest/api/fabric/core/items/bulk-import-item-definitions) to promote Fabric item definitions from a Git repository into Fabric workspaces across multiple environments, with first-class support for service principal authentication and multi-tenant deployments.

## When to use this sample

Choose this sample when one or more of the following apply:

* Your organization promotes Fabric content through GitLab, Bitbucket, or another Git tool that Fabric Git integration does not natively support.
* Your environments (development, test, production) live in different Microsoft Entra tenants.

If your environments share a single tenant and you use a Fabric-supported Git provider, evaluate native [Fabric Git integration](https://learn.microsoft.com/fabric/cicd/git-integration/intro-to-git-integration) and [deployment pipelines](https://learn.microsoft.com/fabric/cicd/deployment-pipelines/intro-to-deployment-pipelines) first.

> [!TIP]
> This repository provides a GitHub Actions workflow as the concrete example, but the approach is not GitHub-specific. The bash scripts and Bulk APIs work identically regardless of your Git provider and can be used from other CI systems without changes.

## How it works

The Bulk Export and Import APIs treat each item definition as code:

* Bulk export reads every supported item in a workspace and returns its definition parts in one asynchronous call.
* Bulk import writes a set of definition parts into a workspace in one asynchronous call, creating new items and updating existing ones.

Item identity travels in each item's `.platform` file as a logical ID. Fabric uses that logical ID to decide whether an incoming item is a create or an update, and it resolves dependencies between items automatically. There is no per-item object ID tracking and no manual ordering.

### Repository format

Items are stored in the native Fabric source format, the same layout Fabric Git integration produces:

```text
fabric/
├── SampleNotebook.Notebook/
│   ├── .platform
│   └── notebook-content.py
└── SampleDataPipeline.DataPipeline/
    ├── .platform
    └── pipeline-content.json
```

Each item lives in a `DisplayName.ItemType` folder. The `.platform` file carries the item type, display name, and logical ID. The remaining files are the item definition.

### Workflow

```mermaid
flowchart LR
  subgraph Dev[Developer inner loop]
    WS[Feature workspace] -- export_workspace.sh --> GIT[(Git repository)]
    GIT -- import_workspace.sh --> WS
  end
  GIT -- merge to main --> CI[CI/CD pipeline]
  CI --> D[Deploy dev]
  D --> T[Deploy test]
  T --> P[Deploy prod]
```

A developer iterates in a Fabric feature workspace, exports the workspace into the repository, and opens a merge request. When the change merges to `main`, the CI/CD pipeline imports the definitions into the dev workspace, then promotes them to test and production behind manual approval gates.

## Repository layout

| Path | Purpose |
|------|---------|
| `scripts/export_workspace.sh` | Export a workspace into the `fabric/` folder. |
| `scripts/import_workspace.sh` | Import the `fabric/` folder into a workspace. |
| `scripts/create_workspace.sh` | Create the target workspace and assign capacity. |
| `scripts/lib/` | Shared bash helpers for logging, auth, config, and API calls. |
| `config/*.env.example` | Per-environment configuration templates. |
| `fabric/` | Sample items in native Fabric source format. |
| `.github/workflows/deploy.yml` | GitHub Actions validation and multi-environment deployment workflow. |

## Prerequisites

* Bash, `curl`, and `jq` available on the runner and your local machine.
* A Fabric capacity that is running.
* A Microsoft Entra app registration (service principal) with a client secret, per environment.
* The service principal granted at least the Contributor role on each target workspace.
* The service principal must have access to any cloud connections referenced by Lakehouse shortcuts or data pipeline activities in the imported items. Grant the SPN at least **Read** permission on each connection via **Manage connections and gateways** in the Fabric portal.
* If shortcuts use connections authenticated with a **workspace identity**, the target workspace's identity must be granted the appropriate Azure RBAC role (for example Storage Blob Data Reader) on the source storage account. This is a manual step after workspace creation because each workspace has its own identity.
* The Fabric tenant setting **Service principals can use Fabric APIs** enabled by a Fabric administrator.
* (Only for `create_workspace.sh`) The service principal must be a **capacity contributor** (or capacity admin) on the target capacity, and the tenant setting **Create workspaces** must include the SPN or its security group. If the SPN does not have these elevated permissions, pre-create the workspaces manually and the import/export scripts will work with just workspace Contributor.

## Setup

### 1. Clone the repository

Fork or clone this repository. This gives you the scripts, config templates, sample items, and CI pipeline definition locally.

```bash
git clone <your-fork-url>
cd fabric-cicd-generic-git
```

### 2. Configure environments

Copy the appropriate template and fill in real values. The resulting `config/*.env` files are gitignored.

```bash
# For service principal mode (CI/CD and local dev with SPN access):
cp config/dev.env.example config/dev.env

# For Azure CLI user-token mode (local dev without SPN access):
cp config/dev-user.env.example config/dev-user.env
```

Each file sets the tenant and workspace name for one environment. SPN configs additionally include client ID, client secret, and capacity. See step 3 for which mode to choose.

### 3. Authenticate

The scripts support two authentication modes, auto-detected based on which environment variables are set:

| Mode | When used | Requires |
|------|-----------|----------|
| **Service principal** | `FABRIC_CLIENT_SECRET` is set | `FABRIC_TENANT_ID`, `FABRIC_CLIENT_ID`, `FABRIC_CLIENT_SECRET` |
| **Azure CLI (user token)** | `FABRIC_CLIENT_SECRET` is NOT set, or `FABRIC_AUTH_MODE=azcli` | `FABRIC_TENANT_ID`, `az login` session |

**Service principal mode** (recommended for CI/CD): Uses the OAuth2 client-credentials flow. Set up a `config/<env>.env` with all three SPN variables. This is the default for pipeline runners.

**Azure CLI mode** (for local dev when you cannot create an SPN): Uses `az account get-access-token` to get a delegated user token from your existing `az login` session. Set up a `config/<env>.env` with `FABRIC_AUTH_MODE=azcli`, `FABRIC_TENANT_ID`, and `FABRIC_WORKSPACE_NAME` (see `config/dev-user.env.example`).

> [!TIP]
> If your shell environment already has `FABRIC_CLIENT_SECRET` set (for example from a parent session), adding `FABRIC_AUTH_MODE=azcli` to your config file explicitly forces Azure CLI auth and clears the inherited SPN variables.

To use Azure CLI mode:

```bash
cp config/dev-user.env.example config/dev-user.env
# Edit with your tenant ID and workspace name

source config/dev-user.env

az login --tenant $FABRIC_TENANT_ID --use-device-code
scripts/import_workspace.sh --env dev-user --source fabric
```

> [!NOTE]
> Azure CLI tokens expire after ~1 hour. If a long operation fails with a 401, run `az login` again.

For CI/CD pipelines, always use service principal mode.

If you cannot create an app registration yourself (many tenants restrict this), request a dev or sandbox service principal from your Fabric or Entra administrator. Ask for a client ID and secret plus Contributor access on the dev workspace.

### 4. (Optional) Create the target workspace

Skip this step if you don't need to create a new workspace.

If the target workspace does not already exist, create it with:

```bash
scripts/create_workspace.sh --env dev
```

This creates the workspace named in `config/dev.env` and assigns it to the configured capacity. If the workspace already exists, the script exits without changes.

To also grant a developer Admin access to the new workspace, pass their Entra object ID:

```bash
scripts/create_workspace.sh --env dev --admin "00000000-0000-0000-0000-000000000000"
```

You can find a user's object ID in the Azure portal under **Microsoft Entra ID > Users > (select user) > Object ID**.

### 5. Run locally

> [!WARNING]
> If your **source** workspace contains Fabric items using connections authenticated with a **workspace identity**, grant the **target** workspace's identity the appropriate Azure RBAC role (for example Storage Blob Data Reader for storage accounts) on the underlying data source before running the export. This is a one-time manual step per workspace.

```bash
chmod +x scripts/*.sh
scripts/import_workspace.sh --env dev --source fabric --dry-run   # validate payload
scripts/import_workspace.sh --env dev --source fabric             # deploy
scripts/export_workspace.sh --env dev --output fabric --prune     # capture changes
```

### 6. Configure GitHub Actions

The included `.github/workflows/deploy.yml` validates pull requests and deploys changes merged to `main`. Create GitHub Environments named `dev`, `test`, and `prod` under **Settings > Environments**. Add these environment variables to each:

| Variable | Notes |
|----------|-------|
| `FABRIC_TENANT_ID` | Service principal tenant ID for that environment. |
| `FABRIC_CLIENT_ID` | Service principal client ID for that environment. |
| `FABRIC_WORKSPACE_NAME` | Target workspace display name. |

Add `FABRIC_CLIENT_SECRET` as an environment secret for each environment. Use separate credentials per environment as needed; no `config/*.env` file is required in CI.

The workflow runs ShellCheck and an import dry run on pull requests and pushes to `main`. A push to `main` deploys to `dev` automatically, then deploys to `test` and `prod` in sequence. To require approval before either promotion, configure **Required reviewers** in the respective `test` and `prod` GitHub Environments. The jobs wait for approval before accessing that environment's variables and secret.

## Scripts

### export_workspace.sh

```text
scripts/export_workspace.sh --env <name> [--output <dir>] [--mode All|Selective] [--items <guids>] [--prune]
```

Exports all (or selected) item definitions from a Fabric workspace into a local folder. The script performs these steps:

1. Authenticates with the service principal configured in `config/<name>.env`.
2. Resolves the workspace display name to a workspace ID via the List Workspaces API.
3. Calls the Bulk Export API (`POST /v1/workspaces/{id}/items/bulkExportDefinitions`) with mode `All` or `Selective`.
4. Polls the long-running operation until completion.
5. Iterates over each entry in the `definitionParts[]` array of the result. Each entry contains a `path` (for example `/SampleNotebook.Notebook/.platform`) and a base64-encoded `payload`. The script decodes the payload and writes it to the corresponding file path under the output folder.
6. If `--prune` is set, deletes any local files in the output folder that were not present in the export result, then removes empty directories. This keeps the local tree in sync when items are renamed or deleted from the workspace.

| Option | Description |
|--------|-------------|
| `--env <name>` | Environment config to load (required) |
| `--output <dir>` | Destination folder (default: `fabric/` at repo root) |
| `--mode All\|Selective` | Export all supported items or only specific ones (default: `All`) |
| `--items <guids>` | Comma-separated item GUIDs for Selective mode |
| `--prune` | Remove local files not returned by the export |

### import_workspace.sh

```text
scripts/import_workspace.sh --env <name> [--source <dir>] [--allow-pairing-by-name] [--no-theme-refresh] [--dry-run]
```

Imports item definitions from a local folder into a Fabric workspace. The script performs these steps:

1. Authenticates with the service principal configured in `config/<name>.env`.
2. Resolves the workspace display name to a workspace ID.
3. Walks the source folder recursively. For each file, it constructs a definition part with the relative path prefixed by `/` (matching the API format) and base64-encodes the file content as the payload.
4. Assembles all parts into a single JSON request body with a `definitionParts[]` array.
5. Calls the Bulk Import API (`POST /v1/workspaces/{id}/items/bulkImportDefinitions`).
6. Polls the long-running operation until completion.
7. Reads `importItemDefinitionsDetails[]` from the result and prints a per-item summary showing the display name, item type, operation (Create or Update), and status (Succeeded or Failed). Exits non-zero if any item failed.
8. Runs [refresh_theme_tables.sh](#refresh_theme_tablessh) so the Light/Dark toggle works in the deployed reports. Exits non-zero if a refresh fails.

| Option | Description |
|--------|-------------|
| `--env <name>` | Environment config to load (required) |
| `--source <dir>` | Source folder containing item definitions (default: `fabric/`) |
| `--allow-pairing-by-name` | Match items by display name and type when logical IDs differ |
| `--no-theme-refresh` | Skip step 8, the theme table refresh |
| `--dry-run` | Build and validate the JSON payload without calling the API |

In `--dry-run` mode, the script prints the total number of definition parts and their paths, then exits. No authentication or network call is performed.

> [!IMPORTANT]
> The `--allow-pairing-by-name` option only works when the target workspace item has **no logical ID** (for example, items created manually through the Fabric portal). If an item was previously deployed via Bulk Import or Git sync, Fabric assigns it a logical ID. Subsequent imports with a different logical ID will fail with `DuplicateDisplayNameAndType` even with pairing enabled, because Fabric treats the existing logical ID as authoritative.

### create_workspace.sh

```text
scripts/create_workspace.sh --env <name> [--admin <user-object-id>]
```

Creates the target workspace and assigns it to the configured capacity. If the workspace already exists, the script prints its ID and exits without changes.

1. Authenticates with the service principal.
2. Calls List Workspaces to check whether the workspace name already exists.
3. If not found, calls `POST /v1/workspaces` with the display name and optional capacity ID from the config.
4. If `--admin` is provided, calls `POST /v1/workspaces/{id}/roleAssignments` to add the specified Entra object ID as a workspace Admin.

| Option | Description |
|--------|-------------|
| `--env <name>` | Environment config to load (required) |
| `--admin <id>` | Entra object ID of a user or group to add as workspace Admin |

### apply_theme_colours.sh

```text
scripts/apply_theme_colours.sh [--source <dir>] [--template <name>] [--buttons-from <name>] [--report <name>]... [--keep-literals] [--no-toggle] [--no-background] [--no-new-types] [--template-log <file>] [--check]
```

Gives every report the light/dark colours and the Light/Dark mode buttons from the template report (default `BT Theme`). CI runs it before each import, so a new report picks up the formatting when it's deployed. Run it locally and commit the result to keep the repo in step with what's deployed.

`BT Theme` is the source of truth. Its `Theme Colours` measures hold each colour's light and dark value. Change a colour there, run the script, and every report follows.

The template should hold one of every visual type the reports use, so its styling can be checked in both modes. Before it touches any report, the script adds each visual type that a report uses but the template lacks (text boxes and images aside):

- One visual of that type is copied onto the template page **New Visual Types**, without its fields, filters or any formatting that reads the report's own model.
- Each hard-coded colour on that type that the rules below don't bind gets its own measure in the template's `Theme Colours` table, named `Colour <Type> <Object> <Property>` (for example `Colour Gauge Target Color`), in the display folder `Colours\<type>`. The light value is the report's colour. The dark value is the dark value of the palette colour with the same light value, or a guess (same hue, lightness mirrored) if there isn't one. Step 1 below copies the new measures to every model, and step 5 binds the colours to them.
- An entry is added to [docs/theme-template-changes.md](docs/theme-template-changes.md) (or the file given by `--template-log`). It lists where the type was found, the new measures and how each dark value was chosen, and a checklist of what's left to do in the template: bind the visual to template fields, check guessed dark values, cover any colours the visual leaves at their defaults, and move the visual to a proper page.

Commit the template changes and the log entry. In CI the template gets the same changes before import, but the log entry is lost with the build. Pass `--no-new-types` to skip this step.

For each report other than the template, the script:

1. Copies the `Theme Colours` and `Display Mode` tables from the template semantic model into the report's semantic model, if they're missing, and adds their `ref table` lines to `model.tmdl`. It leaves out measures that depend on measures that exist only in the template model, such as `Colour Variance`. If the model already has a `Theme Colours` table, the script gives its colour measures the template's light and dark values and adds any colour measures it's missing.
2. Copies the template's custom theme file into the report and registers it in `report.json`, if the report has no custom theme.
3. Adds the Light/Dark toggle:
   - A report-level filter on `'Display Mode'[Mode]`, hidden in the filter pane, holds the mode. The colour measures read it, and because it's report-level it applies to every page, tooltip and drill-through pages included. It starts at `Light`. `Display Mode` slicers, which held the mode in earlier versions, are removed.
   - A **Dark** button, shown in light mode, and a **Light** button, shown in dark mode, copied from the front page (first in page order) of the template (or of the report named by `--buttons-from`), are stacked on every page except tooltip pages. They go where the old slicer was, or top-right. Buttons already on a page are restyled to match the source buttons (size, text, colours, outline and padding), keeping their right edge and vertical centre. To restyle every toggle, change the two buttons on the template's front page and run the script.
   - **Light Mode** and **Dark Mode** bookmarks are written. Each one sets the report filter and swaps which button is visible on every page.

   The template report gets this step too, and nothing else. Pass `--no-toggle` to skip it.
4. Adds a page background that follows the mode. A page's own background colour can't be bound to a measure, so the script copies the template's full-page shape filled with `Colour Background` onto every page that isn't already covered by a visible shape or image (tooltip pages excepted). The shape goes on the bottom layer; if a visual is already there, every visual on the page moves up one layer to make room. Pass `--no-background` to skip this step.
5. Binds visual colours to the `Theme Colours` measures (rules in [scripts/lib/theme_colours.jq](scripts/lib/theme_colours.jq)). A colour the visual hasn't set gets the measure for its role:

| Visual | Property | Measure |
|--------|----------|---------|
| All data visuals | Background, border, title, subtitle | `Colour Surface`, `Colour Border`, `Colour Text`, `Colour Muted Text` |
| Bar, column, line, area, combo and scatter charts | Axis labels and titles, gridlines, legend, data labels | `Colour Muted Text`, `Colour Gridline`, `Colour Text` |
| Charts with a single series | Data colour | `Colour Brand` |
| Card (new), button slicer | Value, label, fill, accent bar | Rules on `Display Mode Index` using the `Colour Text`, `Colour Muted Text`, `Colour Surface` / `Colour Surface Alt` and `Colour Brand` hex values |
| Table, matrix | Cell background and font, per value field | `Colour Surface`, `Colour Text` |

A hard-coded hex colour on any of these visuals, or on a button, shape or navigator, is bound to the `Theme Colours` measure whose light or dark value is nearest, among the measures suited to that property (fills, text or lines). That keeps the design's intent: a purple button follows `Colour Brand`, a red one `Colour Negative`, a near-white card `Colour Surface`. Text on a button with a brand or status-coloured fill keeps its own colour so it stays readable. Series colours in multi-series charts aren't rebound, because matching each one to the nearest theme colour would merge them. Buttons, shapes and navigators only get their hard-coded colours rebound; unset colours on them are left alone.

The script doesn't change colours that already have another source: a measure, rule or gradient. It keeps hard-coded hex colours if you pass `--keep-literals`. It skips images and text boxes (Power BI can't bind text box colours to a measure), and it leaves the page's own background colour alone (see step 4). It also skips reports bound to a semantic model outside this repo (`byConnection`), because it can't add the tables to that model. Running it twice changes nothing the second time. With `--check`, it lists the files that need updating and exits non-zero without writing anything.

### refresh_theme_tables.sh

```text
scripts/refresh_theme_tables.sh --env <name> [--source <dir>] [--dry-run]
```

Bulk import deploys a semantic model's definition but not its data. Until the `Display Mode` table is refreshed it has no rows, so the mode filter matches nothing and reports stay in light mode whichever button is pressed. `import_workspace.sh` runs this script after every import to fix that, unless you pass `--no-theme-refresh`. Run it by hand to refresh without re-importing.

The script finds every local semantic model with a `Display Mode` table and matches it to the deployed model by display name. It then starts an enhanced refresh of only the `Display Mode` and `Theme Colours` tables, so the model's other data isn't reloaded, and waits for each refresh to finish. It uses the Power BI REST API with the same identity as the other scripts. That identity needs Contributor (or higher) on the workspace, and the tenant must allow service principals to use Power BI APIs. `--dry-run` lists the models it would refresh, without signing in.

## Known limitations

* Service principal support depends on item type. The export and import operations succeed only when every item involved supports service principal operations.
* Items that hard-reference another item by workspace or item GUID (for example a pipeline that invokes a specific notebook by ID) need rebinding per environment. The sample keeps items independent to avoid this; parameterize such references when you add them.
* Sensitivity labels are enforced by Fabric. Items with protected labels may not export or import.

## Related resources

* [Introducing Bulk Export and Import APIs for CI/CD in Microsoft Fabric](https://community.fabric.microsoft.com/t5/Fabric-Updates-Blog/Introducing-Bulk-Export-and-Import-APIs-for-CI-CD-in-Microsoft/ba-p/5172183)
* [Bulk Export Item Definitions API reference](https://learn.microsoft.com/rest/api/fabric/core/items/bulk-export-item-definitions)
* [Bulk Import Item Definitions API reference](https://learn.microsoft.com/rest/api/fabric/core/items/bulk-import-item-definitions)
* [Tutorial: CI/CD using the Bulk Import and Export API](https://learn.microsoft.com/en-us/fabric/cicd/tutorial-bulkapi-cicd)
