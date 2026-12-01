# Webapp Switchboard

An [Omarchy](https://omarchy.org) shell plugin that lets you choose which
browser and which browser profile each of your installed web apps opens in.
Work apps in your work profile, personal ones in your own, one in Brave if you
like.

![The switchboard panel open from the bar](preview.png)

It adds a link icon to the bar. Click it for a panel listing every web app
with two dropdowns: **Browser** and **Profile**, filled from the Chromium-based
browsers you have installed and the profiles each one has. A change applies at
once. The icon lights up when a reinstall has undone one of your settings, and
the panel offers **Reapply**.

In the panel:

- **Search**: just type. It matches app names, sites, browsers, profile names
  and key bindings (`shift+x`, `post`). `↑`/`↓` select, `Enter` opens the app,
  `Esc` clears the search and then closes the panel.
- **Profile colours**: each profile gets a colour from your current theme's
  palette, shown as a stripe on its apps and as a chip at the top. Click a chip
  to show only that profile's apps.
- **Key bindings**: each app shows the Omarchy key bindings that open its site,
  as keycap chips. They're coloured like the profile when they follow your
  setting, and red when the app has a setting the bindings don't follow yet
  (see [Key bindings](#key-bindings)).
- **Open**: click an app's name, or select it and press `Enter`.

## Install

```bash
omarchy plugin add https://github.com/herremig/omarchy-webapp-switchboard --enable
```

It lands with the status icons on the right. To put it beside the clock instead:

```bash
omarchy bar move herremig.webapp-switchboard --section centerEnd
```

Or copy the folder to `~/.config/omarchy/plugins/herremig.webapp-switchboard` and run:

```bash
omarchy plugin enable herremig.webapp-switchboard
```

If your web apps already have profiles set by hand, record them as the starting
config once:

```bash
~/.config/omarchy/plugins/herremig.webapp-switchboard/bin/omarchy-webapp-switchboard import
```

To run it as `omarchy-webapp-switchboard` from any terminal:

```bash
ln -sfn ~/.config/omarchy/plugins/herremig.webapp-switchboard/bin/omarchy-webapp-switchboard ~/.local/bin/omarchy-webapp-switchboard
```

Needs `python3` and `update-desktop-database`, both on Omarchy already.

## Command line

```
omarchy-webapp-switchboard list [--json]          every web app: URL, browser, profile (folder and name)
omarchy-webapp-switchboard set <app> [--browser <b>] [--profile <p>] [--dry-run]
omarchy-webapp-switchboard clear <app> [--dry-run]  back to Omarchy's default browser, no profile
omarchy-webapp-switchboard reapply [--dry-run]      make the desktop files match the config again
omarchy-webapp-switchboard profiles [browser]       profiles of a browser
omarchy-webapp-switchboard browsers                 installed Chromium-based browsers
omarchy-webapp-switchboard import [--force]         save the desktop files' current settings as the config
omarchy-webapp-switchboard bindings [--dry-run|--remove]  make the web app key bindings follow your settings
omarchy-webapp-switchboard window-class <url> [--profile <p>] [--browser <b>]
```

- `<app>` is the desktop file's name (`"Microsoft Word"`), any case.
- `--browser` takes `chromium`, `chrome`, `brave`, `edge`, `vivaldi`, `opera`,
  `helium`, a desktop id, or `default` for whatever `omarchy-launch-webapp`
  would use.
- `--profile` takes the folder (`"Profile 5"`) or the display name (`miguel`),
  or `none` to unset. A display name two profiles share is refused as ambiguous.
- `--dry-run` prints the unified diff and changes nothing.

## How it works

A web app is a `.desktop` file in `~/.local/share/applications` whose `Exec=`
runs `omarchy-launch-webapp` or an `omarchy-webapp-handler-*` script, the same
test `omarchy-webapp-remove` uses.

**Profile only, default browser.** The launcher stays Omarchy's own:

```
Exec=omarchy-launch-webapp "https://word.cloud.microsoft/" "--profile-directory=Profile 2"
StartupWMClass=chrome-word.cloud.microsoft__-Profile_2
```

`omarchy-launch-webapp` passes extra arguments to the browser, and the browser
handoff forwards them to an already running browser, so this works either way.
These apps don't depend on the plugin.

**Another browser.** `omarchy-launch-webapp` only ever uses the default browser,
so the app goes through the plugin's launcher, which does the same handoff or
`uwsm-app` start in the browser you picked:

```
Exec=/home/you/.config/omarchy/plugins/herremig.webapp-switchboard/bin/webapp-switchboard-launch --browser brave-browser.desktop --profile Default --url "https://x.com/"
StartupWMClass=brave-x.com__-Default
```

If that browser is later uninstalled, the launcher falls back to Omarchy's
default and says so in a notification.

**HEY and Zoom.** Their handlers translate `mailto:` and `zoommtg:` links, then
call `omarchy-launch-webapp` with no extra arguments. The launcher runs the
handler with a small `bin/shim/omarchy-launch-webapp` first on `PATH`, which
adds your browser and profile and hands back to the real launcher:

```
Exec=/home/you/.config/omarchy/plugins/herremig.webapp-switchboard/bin/webapp-switchboard-launch --profile "Profile 5" --handler omarchy-webapp-handler-hey %u
```

### Key bindings

Omarchy's default web app key bindings, such as `SUPER+SHIFT+X` for X or
`SUPER+SHIFT+ALT+G` for WhatsApp, run `omarchy-launch-webapp <url>` directly and
never read a desktop file. Out of the box they open in the default browser and
profile, whatever you picked here.

To make them follow the switchboard too, opt in once:

```bash
omarchy-webapp-switchboard bindings
```

This writes `~/.config/hypr/webapp-switchboard.lua`, a generated file of
`o.rebind` lines, and prints the one line to put at the **top** of your own
`~/.config/hypr/bindings.lua`:

```lua
pcall(dofile, os.getenv("HOME") .. "/.config/hypr/webapp-switchboard.lua")
```

The plugin never edits `bindings.lua` or anything in Omarchy itself; adding
that line is your choice. Then, for example:

```lua
o.rebind("SUPER + SHIFT + X", "X", "omarchy-launch-webapp https://x.com/ '--profile-directory=Profile 5'")
```

- A binding is overridden only when its site belongs to an app you've
  configured: X Post follows X, HEY's Email and New email follow HEY. Bindings
  for sites with no configured app (ChatGPT, Grok, ...) are left to Omarchy.
  If two configured apps share a site with different settings, the one with the
  exact URL wins; otherwise the binding is left alone and the file says why.
- Launch-or-focus bindings (WhatsApp, Google Messages, ...) keep focusing an open
  window and only change what they launch.
- Once the file exists, `set`, `clear`, `reapply` and `import` keep it up to
  date and reload Hyprland, and `--dry-run` shows its diff too.
- It's loaded before your own bindings, so anything you rebind yourself further
  down `bindings.lua` still wins. It does nothing when
  `omarchy_preinstalled_bindings = false`.
- `pcall` means a missing file is ignored, so removing the plugin can't break
  your Hyprland config.
- New default bindings from an Omarchy update are picked up the next time a
  setting changes or you run `bindings` again.

To go back to Omarchy's bindings: `omarchy-webapp-switchboard bindings --remove`,
then delete the line from `bindings.lua`.

### Window class

Chromium names an app window `chrome-<host>_<path>-<profile folder, spaces as
underscores>`. `omarchy-webapp-window-class` always assumes `-Default`, so
whenever the profile or browser changes, `StartupWMClass=` is rewritten to
match; titlebars and launch-or-focus depend on it. A web app missing the line is
given one. Handler apps (HEY, Zoom) open at different URLs per link, so their
class is left alone.

The `chrome-` prefix is verified for Chromium and Google Chrome. Brave
(`brave-`), Edge (`msedge-`), Vivaldi, Opera and Helium use their own prefix;
if a titlebar shows the page title instead of the app name, check the real class
with `hyprctl clients` and open an issue.

### Safe edits

- Only `Exec=` and `StartupWMClass=` in the `[Desktop Entry]` group change. The
  URL and any other browser flags are written back exactly as they were, quoting
  included; `[Desktop Action]` groups are untouched.
- Edits are idempotent: there is never a second `--profile-directory`, and
  setting what's already set changes nothing.
- Before each write the file is copied to
  `~/.local/state/omarchy/webapp-switchboard/backups/<time>/` (the last 30 runs
  are kept). Backups stay out of the applications folder so they never show up
  in the launcher. Files are replaced atomically with their mode kept, then
  `update-desktop-database ~/.local/share/applications` runs.
- Profile folders and browser ids are validated before they reach a desktop
  file, and the panel runs the command line with an argument list, never a
  shell string.

### Config and drift

Your choices live in `~/.config/omarchy/webapp-switchboard.json`, keyed by app
name:

```json
{
  "version": 1,
  "apps": {
    "Microsoft Word": { "profile": "Profile 2" },
    "X": { "browser": "brave-browser.desktop", "profile": "Default" }
  }
}
```

Reinstalling a web app with `omarchy-webapp-install` rewrites its desktop file
and drops the setting. `list` marks such apps `[drift]`, the bar icon lights up,
and `reapply` (or the panel's **Reapply** button) restores them. Apps with a
profile that aren't in the config are shown as `[not in config]`; run `import`
to adopt them.

## Bar widget settings

| Key | Default | |
|---|---|---|
| `refreshIntervalMin` | `30` | How often the icon checks for undone settings |

IPC: `omarchy-shell herremig.webapp-switchboard toggle` (also `open`, `close`,
`refresh`).

## Tests

```bash
tests/run.sh
```

Everything runs in temp directories with stub browsers and stub Omarchy
commands: desktop-file rewriting (quoted and unquoted URLs, profiles with
spaces, `Default`, clearing, duplicate flags, handler apps, escapes, action
groups), window-class parity with `omarchy-webapp-window-class`, the CLI end to
end (import, set by name, ambiguity, dry run, backups, drift and reapply), the
generated key bindings (run through a Lua interpreter, then each command run
through the shell the way Hyprland and `omarchy-launch-or-focus` would) and the
launcher and shim.

## Remove

Run `omarchy-webapp-switchboard clear` for any app set to a non-default browser
or a handler app with a profile (their `Exec=` points into this folder), then
`omarchy plugin remove herremig.webapp-switchboard`. Profile-only apps keep
working without the plugin.

If you turned on the key bindings, run `omarchy-webapp-switchboard bindings --remove`
first and delete its line from `~/.config/hypr/bindings.lua`.

## License

MIT
