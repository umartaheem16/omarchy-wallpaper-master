# Wallhaven

An Omarchy shell bar widget that keeps your desktop fresh with toplist
wallpapers from [wallhaven.cc](https://wallhaven.cc), changing them on a
schedule you pick.

![Wallhaven panel](preview.png)

Click the bar icon for a preview of the current wallpaper, a button to fetch a
new one now, a link to its wallhaven page, and these settings:

| Setting       | Options                                                        | Default    |
|---------------|----------------------------------------------------------------|------------|
| Auto change   | on / off                                                       | on         |
| Pause while away | skip changes after 5 minutes without input                  | on         |
| Change every  | 1 minute – 24 hours                                            | 1 hour     |
| Categories    | General, Anime, People (any combination)                       | General    |
| Purity        | SFW, Sketchy, NSFW (any combination)                           | SFW        |
| Toplist range | last day, 3 days, week, month, 3 months, 6 months, year        | last month |
| Keep downloads for | 1, 3, 7, 14, or 30 days                                   | 7 days     |
| API key       | needed only for NSFW                                           | none       |

The panel also shows how many downloaded wallpapers are on disk and their
total size, with a **Clear now** button.

## Requirements

- Omarchy 4.5 or newer (Omarchy shell plugins)
- `curl`, `jq`, `file`, and `util-linux` (`flock`), which Omarchy ships
- Network access to `wallhaven.cc` and `w.wallhaven.cc`
- Optional: a [Wallhaven API key](https://wallhaven.cc/settings/account),
  required only for NSFW results

## Install

```sh
omarchy plugin add https://github.com/edwinkrisnha/omarchy-wallpaper.git --enable
```

Auto change is on by default, so the first wallpaper arrives within about 15
seconds. Turn it off in the panel if you only want to change wallpapers by
hand.

For local development, symlink the checkout instead:

```sh
ln -s ~/source/omarchy/omarchy-wallpaper ~/.config/omarchy/plugins/edwin.wallhaven
omarchy-shell shell rescanPlugins
omarchy plugin enable edwin.wallhaven --section right
```

The shell's hot reload doesn't follow symlinks. After editing the QML, run
`omarchy restart shell`.

## Usage

- **Click** the 󰸉 icon to open the panel. Press **N** or **Space** for a new
  wallpaper, **Esc** to close. Scroll the panel when it extends beyond the
  screen; a scrollbar appears when there is more content below.
- The panel header shows the countdown to the next change. The icon dims while
  auto change is off.

### Hotkey and IPC

```sh
omarchy-shell edwin.wallhaven next     # new wallpaper now
omarchy-shell edwin.wallhaven toggle   # open/close the panel
omarchy-shell edwin.wallhaven open
omarchy-shell edwin.wallhaven close
```

Bind `next` to a key in `~/.config/hypr/bindings.lua` to skip a wallpaper you
don't like.

## Configuration

The panel saves settings on the widget's entry in
`~/.config/omarchy/shell.json`; you can also set them with `omarchy bar set`:

| Key               | Type                                         | Default       |
|-------------------|----------------------------------------------|---------------|
| `enabled`         | boolean                                      | `true`        |
| `pauseWhenAway`   | boolean                                      | `true`        |
| `intervalMinutes` | number, 1–1440                               | `60`          |
| `categories`      | list of `general`, `anime`, `people`         | `["general"]` |
| `purity`          | list of `sfw`, `sketchy`, `nsfw`             | `["sfw"]`     |
| `range`           | `1d` `3d` `1w` `1M` `3M` `6M` `1y`           | `"1M"`        |
| `keepDays`        | `1` `3` `7` `14` `30`                        | `7`           |

## How it works

- `wallhaven-fetch` queries the Wallhaven search API
  (`sorting=toplist&topRange=<range>`), picks a random wallpaper from a random
  page while skipping the last 300 it showed, downloads it, and sets it with
  `omarchy theme bg set`.
- Only image URLs on `https://w.wallhaven.cc/full/` are accepted. Downloads are
  HTTPS-only, capped at 60 MB, and must be a real JPEG or PNG. Nothing
  downloaded is ever executed.
- The schedule is checked every 15 seconds against the time of the last
  change, so it survives shell restarts and suspend. After a failed fetch it
  waits up to 5 minutes before retrying.
- Changes only happen while you're at the computer. Nothing runs while
  suspended or hibernated. While the screen is locked (Omarchy's lock screen,
  or a clone of it that keeps its `lock isLocked` IPC call), changes wait.
  With **Pause while away** on, they also wait after 5 minutes without input;
  idle inhibitors such as video playback count as activity. A change that
  came due in the meantime happens as soon as you're back.
- Without a network connection it waits quietly and checks again every
  minute.
- Changing the Omarchy theme sets that theme's background; the next scheduled
  change switches back to a Wallhaven wallpaper.

### Files

| Path                                         | Contents                                   |
|----------------------------------------------|--------------------------------------------|
| `~/.local/share/omarchy-wallhaven/`          | downloaded wallpapers (see cleanup below)  |
| `~/.local/state/omarchy-wallhaven/`          | current wallpaper and recent history       |
| `~/.config/omarchy-wallhaven/apikey`         | your API key, if set                       |

### Cleanup

Downloaded wallpapers are deleted once they haven't been on screen for the
**Keep downloads for** period (7 days by default). Cleanup runs every hour and
after each new wallpaper, and at most 20 are kept regardless of age. The
wallpaper on screen is never deleted. **Clear now** deletes all the others
right away. From a terminal, run `wallhaven-fetch clean <days>` from the plugin
folder (`0` deletes all but the current one).

## Security notes

- The API key is stored in its own file with mode `0600`, never in
  `shell.json`, and is sent as an `X-API-Key` header through curl's stdin
  config, so it never appears on a command line.
- The key is sent only to the search API (`https://wallhaven.cc/api/v1/search`).
  Image downloads are unauthenticated, and no request follows redirects, so
  the key can't be forwarded to another host.
- Text from the Wallhaven API is validated before use and shown as plain text.
- NSFW is off by default and only works with your own API key.

## Removal

```sh
omarchy plugin remove edwin.wallhaven
rm -rf ~/.local/share/omarchy-wallhaven ~/.local/state/omarchy-wallhaven ~/.config/omarchy-wallhaven
```

Your current background stays until you change it or switch themes.

## License

[MIT](LICENSE)
