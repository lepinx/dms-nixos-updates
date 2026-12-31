# NixOS Updates (DMS plugin)

Bar widget, panel and details view for Dux Modular Shell (DMS) that show what
a NixOS update would bring, like `apt list --upgradable` on Debian: the flake
inputs that have new commits and the package versions of your NixOS
configuration that change with them (`brave 1.97.59 → 1.98.60`). The bar
widget shows the count in a highlight colour, the compact panel a preview and
the details view everything at once, with a link to the changelog or the
revision comparison of every row.

Checking does not touch your configuration: `flake.lock` stays as it is,
nothing is built or installed, `git` is never run. Updating is up to you,
through the command you set for the panel's **Update** button.

![NixOS Updates panel with pending package and input updates](screenshot.png)

## Credit and licence

Port of the Noctalia community plugin
[`dmopp/nixos-updates`](https://github.com/noctalia-dev/community-plugins)
by **dMopp**, licensed **MIT** (see [`LICENSE`](LICENSE)). The check script
logic, the token validation rules and the diff semantics (packages told apart
by name, inputs compared by `narHash`, count = listed rows) are ported from
the reference source — `scripts/check.sh` in particular reuses near-verbatim
fragments of the reference `check.sh`; the UI is rewritten in QML for DMS.
The original MIT licence applies to this port.

## Components

| File | Role |
| --- | --- |
| `plugin.json` | Manifest: composite plugin (`daemon` + `widget`), settings, permissions |
| `Settings.qml` | Settings page (flakes dir, configuration, interval, update command, …) |
| `scripts/check.sh` | The check: writes nothing outside its temp dir, the state file and the lock cache, prints the JSON contract |
| `Daemon.qml` | Scheduling, state, notification, IPC, owns the panel and the details view |
| `Widget.qml` | Bar pill: snowflake glyph + count |
| `Panel.qml` | Compact DPopout panel: preview rows (capped), Check now / Update / Clean up |
| `Details.qml` | Details view: full table with search and kind filter, opened from the compact panel |

## Settings

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `flakeDir` | folder | `/etc/nixos` | Flake directory to check (symlinks resolved) |
| `nixosConfiguration` | string | `""` | NixOS configuration name; empty = the current hostname |
| `checkIntervalHours` | int (1–168) | `6` | Hours between automatic checks |
| `lockTtlMinutes` | int (0–1440) | `60` | Minutes a resolved upstream lock is reused before re-resolving; `0` always re-resolves |
| `updateCommand` | string | `""` | Command the panel's **Update** button runs, inside the flake directory; while it is empty the button is disabled |
| `checkPackages` | bool | `true` | Evaluate `environment.systemPackages`, the kernel and the Home Manager users' `home.packages` under both locks |
| `notify` | bool | `true` | Desktop notification once per fresh result with `count > 0` |
| `githubTokenFile` | file | `""` | Optional fine-grained GitHub token, passed to `nix` through the environment only |
| `ignoredInputs` | string | `""` | Input names to leave out of the input list, comma or newline separated |

The GitHub token file is validated before any `nix` call: it must exist, be
owned by the invoking uid, have mode `400` or `600`, live outside the flake
directory (Nix copies flake directories to the world-readable store), and be
exactly one line matching `[A-Za-z0-9_]+` (a second line is refused as
`token_format`). On refusal the check reports the code (`token_missing`,
`token_format`, `token_owner`, `token_mode`, `token_in-flake`) instead of
running.

## Lock cache

The lock the update would produce is cached next to the state file, as
`<state dir>/resolved.lock` (`--lock-cache` overrides the path; it is never
placed inside the flake directory and `flake.lock` stays untouched on every
path). A check reuses the cached lock for `lockTtlMinutes` (default 60, `0`
always re-resolves): only once the cache is older than the TTL does the check
run `nix flake update` again and install the freshly resolved lock as the new
cache.

The split matters because the two paths differ in cost by orders of
magnitude: a check against the cached lock evaluates your configuration and
takes seconds, while refreshing the lock makes Nix download and evaluate the
new nixpkgs revision, which can take a few minutes. The first check after the
TTL expires pays that cost — the panel hints at it while the check runs, with
the elapsed seconds in the status line.

Without a result file (`--result-file`) there is nowhere durable to keep the
cache, so every run resolves anew, as before.

## Check script JSON contract

`scripts/check.sh` prints one JSON object on stdout, valid even on partial
failures, and — when `--result-file` is given — writes it there, but only when
the check succeeded, so a failed run never destroys the last known lists:

```json
{
  "count": 3,
  "packages": [
    {"name": "brave", "old": "1.97.59", "new": "1.98.60", "kind": "changed",
     "changelog": "https://github.com/brave/brave-browser/releases"}
  ],
  "inputs": [
    {"name": "nixpkgs", "source": "github:NixOS/nixpkgs/nixos-25.05",
     "oldRev": "abc1234", "newRev": "def5678",
     "oldDate": "2025-01-01T00:00:00Z", "newDate": "2025-02-01T00:00:00Z",
     "compareUrl": "https://github.com/NixOS/nixpkgs/compare/abc1234...def5678"}
  ],
  "keys": ["input:nixpkgs:def5678", "pkg:brave:1.98.60"],
  "fresh": true,
  "lockCached": true,
  "lockAgeMinutes": 12,
  "error": null,
  "checkedAt": "2025-12-28T10:00:00Z"
}
```

- `count` is the number of listed rows (package changes + inputs with new
  commits). An input with new commits counts even when no package version
  changes.
- Packages are told apart by name, so a rename shows up as `removed` plus
  `added`; `kind` is `changed`, `added` or `removed`. `changelog` is where to
  read what changed: the package's `meta.changelog` from nixpkgs when set (for
  removed packages the old configuration still carries the metadata); else the
  releases page `https://github.com/<owner>/<repo>/releases` when
  `meta.homepage` points at a GitHub repository; else `null` (the UI shows
  "No changelog").
- Inputs are direct inputs of the flake whose locked content (`narHash`)
  differs; `oldRev`/`newRev` are short revisions, dates from `lastModified`.
  Inputs listed in `ignoredInputs` are left out. `compareUrl` is the comparison
  of both locked revisions when the input's locked source is on GitHub,
  GitLab (`/-/compare/`) or Codeberg — from the `original`'s `owner`/`repo` (a
  self-hosted `host` overrides the base), or from a `git`-type URL on one of
  those forges; else `null` (the UI shows "No comparison available").
- Only plain http(s) URLs pass through into `changelog`/`compareUrl`: a host,
  then a port or a path, query or fragment — no `file://`, local paths or shell
  metacharacters.
- `keys` is one key per pending row; `fresh` compares it against the previous
  state file, so the daemon notifies only about updates not seen before.
- `lockCached` says whether the updated lock was reused from the lock cache
  (within `lockTtlMinutes`) instead of freshly resolved; `lockAgeMinutes` is
  the cached lock's age in whole minutes, or `null` on a fresh resolution.
- Error codes: `token_missing`, `token_format`, `token_owner`, `token_mode`,
  `token_in-flake`, `no_flake`, `no-lock`, `lock` (offline / rate limit /
  bad token classified in the message), `eval`, `missing-dep`, `internal` (a
  local step such as the temp directory failed). On error the rows still list
  whatever could be computed, `fresh` is `false` and the state file is not
  written. A bad invocation (missing option value, unknown option) prints
  usage on stderr and exits 2 instead of printing JSON.

The last result is kept in `$XDG_DATA_HOME/dms-nixos-updates/last.json`, so a
restart shows the last check immediately and notifications do not repeat.

## How the check works

1. Unless a cached resolved lock (see **Lock cache**) is still within its
   TTL, `nix flake update --flake <dir> --output-lock-file <temp>` writes the
   lock the update would produce — to a temp directory, never into the flake
   — and installs it as the new cache.
2. The two locks are compared with `jq` (inputs by `narHash`).
3. `nix eval --reference-lock-file <lock> <dir>#nixosConfigurations.<name>.config
   --apply ...` lists the packages (name, version, `meta.changelog`,
   `meta.homepage`) under each lock; with
   nothing to update the old list is reused instead of a second eval.
4. Both lists are diffed by package name.

Every `nix` call runs with a 6-minute timeout, no stdin, and hardened options
(`accept-flake-config false`, `allow-unsafe-native-code-during-evaluation
false`, `max-jobs 0`, no builders): nothing is built, flake-provided nix
config is not accepted, and `builtins.exec` is off. Three calls can run per
check (one update, two evals), so the script's worst case is 18 minutes —
the daemon kills it at 20. When Nix cannot reach an input it exits 0 with
cached revisions; the script detects that ("unable to download" in its
output) and reports an error instead of presenting a meaningless lock.

## Panel and details view

The compact panel (opened by the bar widget, IPC or the daemon) shows the
pending updates like `apt list --upgradable`: package changes first, then the
flake inputs with their revisions and dates.

- At most **eight rows** are visible in all; where the list is cut, one button
  below says how many updates are hidden and opens the details view
  ("9 more · show all 17 updates", the same count as the header).
- When everything fits but updates are pending, the same button sits under the
  list ("Show all 17 updates in the details").
- The maximize button in the header opens the details view as well.
- A row with a changes link opens it on click (via `xdg-open`), in the compact
  panel too; rows without one stay inert.
- The footer keeps **Check now**, **Update** and **Clean up**; error and empty
  states are unchanged.

The details view is one wider and taller popout with the same anchoring: a
table of name, installed version, new version and where to read the changes
(a link, or the muted note "No changelog" / "No comparison available"), plus
a search field filtering by name (packages also match their versions, inputs
their source) and a filter by kind (All / Packages / Inputs, the same count
per kind as the header). A click on a row with a link opens it; every opening
starts with an empty search and all kinds shown. Footer actions are shared
with the compact panel.

Times are shown in your system's local timezone (the raw ISO timestamp stays
in the state file and the IPC `status` output). While a check, an update or
the garbage collection runs, the status line and the widget tooltip show the
elapsed seconds. The panel notes that the first check after an input bump has
to download and evaluate the new revision, which can take a minute or two;
while the update command runs it names the command and the flake directory,
and while the garbage collection runs it says so.

## Daemon behaviour

- At start: load the state file; run a check only when the last result is
  older than `checkIntervalHours`; then check on that interval.
- After a failed lock resolve (`lock`: no network, GitHub quota) it retries
  every 15 minutes and keeps showing the last known lists. Other errors
  (`no_flake`, `no-lock`, `eval`, `missing-dep`, `internal`, the token codes)
  repeat until something changes, so they wait for the regular interval. The
  interval stays armed after every check, failures included.
- The flake's `flake.lock` is watched: when it changes (an update run in a
  terminal, `nju`, the Update button), a check follows once the writes settle
  (20 s), so the count drops without waiting for the interval. That check
  re-resolves the upstream lock (`--lock-ttl 0`), because the cached resolve
  may predate the change or belong to the previous flake directory. A
  fingerprint of the lock the last successful check compared against is kept
  in `<state dir>/lock-stamp.json`, so a change made while the shell was off
  triggers a check on the next start as well.
- Notifications: one desktop notification per fresh result with
  `count > 0` when `notify` is on; deduplicated through the state file.
- **Update** runs `updateCommand` (set in the plugin settings) inside the
  flake directory through a shell, so quotes, `&&` and pipes work as typed,
  and checks again right away; the button is disabled while `updateCommand`
  is empty. The check after a successful update re-resolves the lock
  (`--lock-ttl 0` for that one check) so it compares against the just-bumped
  `flake.lock` instead of the cached pre-update one.
- **Clean up** starts `nix-gc.service` when the system has one (it runs the
  configured `nix.gc` rules), else plain `nix-collect-garbage`. Starting the
  system unit needs polkit approval, so the prompt is left enabled for the
  DMS polkit agent; if it is denied or the unit fails, the user's own
  `nix-collect-garbage` runs instead and the toast says so.

## IPC

```bash
dms ipc call nixosUpdates check        # run a check now
dms ipc call nixosUpdates status       # JSON: count, checking, error, checkedAt, …
dms ipc call nixosUpdates togglePanel
dms ipc call nixosUpdates openPanel
dms ipc call nixosUpdates closePanel
dms ipc call nixosUpdates openDetails  # open the details view
dms ipc call nixosUpdates closeDetails
dms ipc call nixosUpdates toggleDetails
dms ipc call nixosUpdates update       # run updateCommand
dms ipc call nixosUpdates cleanup      # run the Nix GC
```

All handlers return a short status string (`CHECKING`, `OPENED`, `CLOSED`,
`UPDATING`, …).

## Dependencies

`nix` (flakes, `--output-lock-file`/`--reference-lock-file`; tested with Nix
2.35.6), `jq`, `bash`, coreutils, `grep`, `sed`, `diffutils` (`cmp`),
`timeout`, `xdg-utils` (`xdg-open` for the changelog and compare links), and
systemd's `systemctl` plus `nix-collect-garbage` (ships with `nix`) for
**Clean up**.

## Deferred from the reference plugin

Not ported from the reference plugin: the "Estimate download size" button
(`nix build --dry-run`), a standalone Home Manager `homeConfiguration`
compare, `flake_as_path`, the "restart needed" glyph, Flatpak updates, and
tack pin support (a `.tack/pins.lock.json` in the flake directory).
