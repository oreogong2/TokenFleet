# TokenFleet Windows 10/11 client

> **Beta client:** members have reported successful real-world use. The release
> gate also runs on a real Windows GitHub runner and covers DPAPI, Task Scheduler,
> source install, in-place upgrade, preview/status and uninstall. A production
> community enrollment/sync smoke test and Windows 10/11 hardware sign-off are
> still required before a release may call Windows fully certified.

This is the source-distributed Windows participant client for the private
TokenFleet community. It does not use WeChat, a member login, or an AI-provider
account. An administrator creates the participant nickname on the server and
issues a separate one-time code for every device.

## Supported in v1

- Native Codex JSONL under `%USERPROFILE%\.codex\sessions`.
- Native Claude Code JSONL under `%USERPROFILE%\.claude\projects`.
- With experimental sources enabled, native profiles from T3 Code, Paseo, Orca
  and supported local Claude Desktop sessions also count toward Codex or Claude
  Code. Shared provider records are deduplicated. See the
  [supported layouts](../../docs/AGENT_SUPPORT.md) for scope and limitations.
- ZCode 0.16.5-compatible request usage under
  `%USERPROFILE%\.zcode\cli\db\db.sqlite`. TokenFleet opens the database
  read-only and queries only completed rows from `model_usage`; it never opens
  ZCode `transcript.jsonl` files or reads Coding Plan credentials/quota.
- Exact daily `date × tool × model` aggregates using the existing TeamSync v1
  HMAC contract. If a relevant local record cannot be safely attributed, the
  affected Claude Code aggregate is withheld instead of being reported as exact.
- Independent installation UUID and server credential per Windows device, so
  several computers add to the same participant without sharing an AI account.
- Current-user Windows DPAPI storage. The device secret is never written or
  logged in plaintext and is not put in Windows roaming settings.
- Version beta.19 adds daily receipt comparison, a manual sync action, signed personal device totals and trend comparisons. The local page checks the fixed community's release notice. Only a user-confirmed upgrade fetches the official source tag and verifies the full commit. A failed program swap restores the previous app directory.
- A Task Scheduler job every six hours, with a current-user login fallback, plus `status`, `preview`, `sync`,
  `open-rank`, and `uninstall` commands.
- The dashboard shows local totals for today, this week and the last 365 days
  (including today, Shanghai time). Today's community rank covers all linked
  devices and loads separately, so an offline server cannot delay local totals.
- Twenty-one experimental sources share one switch, including Gemini CLI,
  MiMo Code, MiniMax Code, Roo Code and the legacy Kilo Code extension. The switch
  defaults on and can be disabled from the local dashboard or with
  `tokenfleet experimental disable`. Never-configured installs adopt the new
  default; an explicit prior choice is preserved. Automatic experimental history
  is capped at 365 days.
- Manual Cursor Usage CSV import. Cursor is never scanned automatically and uses
  the normal client history window instead of the automatic-source 365-day cap.
  Copilot OTel remains empty until the user enables its file exporter; accepted
  spans are labeled `Copilot CLI` or `Copilot Chat` according to their source.

ZCode remains automatically collected when its usage database exists and is not
controlled by the experimental switch. CC Switch is deliberately **not collected
in Windows v1**. Its proxy database
can overlap the native Codex/Claude JSONL. Uploading both before the same
cross-source deduplication has been proven would over-count usage.

## Install from a reviewed source checkout

Prerequisite: Windows 10/11 and Python 3.10 or newer. Python can be installed
from an ordinary terminal if it is absent:

```powershell
winget install Python.Python.3.12
```

If you already have beta.20 or paused sync, do not rerun older installers.
They may replace the app and recreate startup tasks. This release retains the
pinned origin while migrating the local installation record. Keep the files
if an older installer rejects that format.

Use the [verified Git checkout instructions](../../docs/UPGRADE-beta.21.md#windows).
A browser download can carry an Internet zone marker. If Windows blocks a
script, stop and keep the installed client. Do not weaken your execution policy.
In a verified checkout, run

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\clients\windows\install.ps1 `
  -CommunityServer https://token.ipwriter.com
```

`https://token.ipwriter.com` is the official TokenFleet community origin and is
used only as a client installation parameter. It is not a member Web entry;
do not open the bare origin in a browser. Member Web access uses `/install`,
`/rank`, or the complete batch invitation link. If your community runs its own
server, use the origin your administrator provides instead — do not guess.

The installer validates and pins that canonical HTTPS origin in a non-secret,
integrity-checked installation file, copies only this client to
`%LOCALAPPDATA%\TokenFleet`, adds its
`bin` directory to the current user's `PATH`, and does not read Codex or Claude
credentials. Re-running the installer must supply the same origin; changing it
requires uninstalling first. `-ValidateOnly` checks the origin and upgrade
compatibility without writing installation files. Open a new terminal after installation.

## Connect each device

```powershell
tokenfleet connect
```

The command asks for the one-time code with hidden input. There is intentionally
no `--server` or `--code` argument, so neither the destination nor code can be
changed at enrollment time or left in PowerShell history/process arguments. Run
the command separately on every computer with a new
code generated for the same nickname.

## Everyday commands

```powershell
tokenfleet preview
tokenfleet status
tokenfleet sync
tokenfleet open-rank
```

`preview --json` reports the ZCode collector as `ok`, `missing_db`,
`schema_mismatch`, or another non-sensitive diagnostic. `preview` and `status`
never print prompt text, response text, code, source
paths, AI account IDs, enrollment codes, or the device secret. `open-rank`
opens only `<connected HTTPS origin>/rank` without credentials in the URL.

## Uninstall

```powershell
tokenfleet uninstall --yes
```

This removes the scheduled task, local state, DPAPI ciphertext, installed files,
and the user PATH entry. It does not touch `.codex`, `.claude`, `.zcode`, other AI tools,
their third-party credentials, or server-side history. Ask an administrator to
disable the old device if immediate server-side revocation is required.

### Sync recovery

Newly registered sync tasks use XML with the current interactive user and least
privilege. Tasks run every six hours and at login, permit battery operation, and
start when available after a missed run. Existing installations keep their task or login startup choice.
Upgrading does not create a missing task, re-enable a disabled one or switch
startup methods. For an active, recognized legacy task, the installer points
the existing CLI action to the bundled Python runtime. For a disabled legacy
task, verify the Python path in Task Scheduler before opting back in.
A one-off sync leaves startup unchanged. A disabled task or
login entry may be reported as `paused`; if verification fails, check Windows
Task Scheduler and Startup Apps before restarting sync.

`tokenfleet status` and the local dashboard show last success, last attempt,
a bounded generic failure message, and rejected upload bucket count. Clock skew
gets one signed retry; identifiable HTTP 422 bucket errors isolate only those
rows. Rejected rows are excluded from uploaded totals. Collector diagnostics
count omitted records without retaining server validation inputs or log contents.
