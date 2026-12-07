# Now Playing Wallpaper

Shows the album art of whatever you are listening to on the monitor you
choose, while leaving Omarchy's normal theme wallpaper visible everywhere
else. The album-art layer is removed when playback stops or the player
closes.

It works with **any MPRIS player**: Spotify (official client or
[Omarchy Spotify](https://github.com/stappmus/Omarchy-Spotify)), YouTube Music,
Apple Music, Tidal and Deezer, whether you use a desktop app (tidal-hifi,
Cider, Pear Desktop, ...) or the web player in a browser or Omarchy web app.

Players only hand out small covers (Spotify 640 px, browsers a 96–150 px
thumbnail). Turn on **Highest resolution** and the plugin looks the album up
on Apple Music's catalogue, which has the original masters at up to
4000 × 4000 px, then on Deezer (1900 px), whichever service is actually
playing. It is off by default because it sends the artist and album name to
those services (see [Privacy](#privacy)).

This is the successor to
[omarchy-spotify-wallpaper](https://github.com/emilsall/omarchy-spotify-wallpaper),
which only followed Spotify.

## Features

- Album art of any player becomes the desktop wallpaper while music plays
- The player's cover at the largest size its server offers, or, opt-in,
  original covers from Apple Music, then Deezer
- **Sources**: only music (music apps, and browser tabs that report an
  album, which ignores browser videos) or any media at all
- Icon placement can be switched between the left, centre, and right Omarchy
  bar sections; left is the default
- Multi-monitor targeting from the settings panel:
  - **Auto** resolves to the focused monitor whenever album art is generated
    and keeps that resolved output stable until the next wallpaper update
  - **All** displays album art on every connected monitor
  - **Named output** (for example, `DP-1` or `DP-2`) pins album art to that
    specific Hyprland output while other monitors retain the Omarchy wallpaper
- Three crop modes: **Fullscreen**, **Centered** (adjustable 10–100%),
  **Native** resolution
- Optional blur effect — blurs the fullscreen art, or uses a blurred backdrop
  behind the art in centered modes
- Optional track info overlay (artist – album – title) rendered in the current
  theme's colors — pill-style card on fullscreen, below the art on centered modes
- Re-renders automatically on theme switches so colors always match
- Restores your theme wallpaper on pause, stop, or player close (toggleable)
- Settings panel in the Omarchy bar with native panel UI

## Screenshots

The settings panel, over a centered cover with a blurred backdrop:

![Settings panel](screenshots/panel.png)

**Fullscreen** — the cover fills the screen, with the track card:

![Fullscreen](screenshots/full.png)

**Fullscreen with blur:**

![Fullscreen with blur](screenshots/blur-full.png)

**Centered** at 60% of the screen height, on the theme background:

![Centered](screenshots/centered.png)

**Centered with blur** — a blurred copy of the cover as the backdrop:

![Centered with blur](screenshots/blur-centered.png)

**Native with blur**, track info off — the cover at its original size, shrunk
to fit the screen:

![Native with blur](screenshots/native-blur.png)

## Requirements

- Omarchy (Quattro shell)
- Hyprland (provided by Omarchy)
- `playerctl`, `jq`, `imagemagick`, `curl`

## Fresh install

```sh
omarchy plugin add https://github.com/emilsall/omarchy-now-playing-wallpaper.git --enable
```

Omarchy clones and validates the plugin, enables its bar widget, and stores it
at `~/.config/omarchy/plugins/emilsall.now-playing-wallpaper`.

Nothing is set up until you ask for it. Click the widget's icon (dimmed until
setup is done) to open its panel, and click **Install background service**.
That enables the `omarchy-now-playing-wallpaper.service` user service and
installs the Omarchy `theme-set` hook. If any required packages (`playerctl`,
`jq`, `imagemagick`, `curl`) are missing, the panel says so under
**DEPENDENCIES REQUIRED**, and the same button installs them first, asking for
your password through Omarchy's polkit agent.

Manual setup or repair:

```sh
~/.config/omarchy/plugins/emilsall.now-playing-wallpaper/install.sh --install-deps
```

### Coming from omarchy-spotify-wallpaper

The two plugins draw the same wallpaper layer, so run only one. Remove the old
one first:

```sh
omarchy plugin disable emilsall.spotify-wallpaper
~/.config/omarchy/plugins/emilsall.spotify-wallpaper/uninstall.sh
omarchy plugin remove emilsall.spotify-wallpaper
```

## Upgrade

```sh
omarchy plugin update emilsall.now-playing-wallpaper --yes && omarchy restart shell
```

The background service notices the updated script and reloads itself.

## Settings

Click the disc icon in the bar to open the settings panel. Right-click the
icon to quickly toggle the plugin on/off.

| Setting | Description |
|---------|-------------|
| Enabled | Master on/off. Turning it off removes the album-art layer and reveals the normal Omarchy wallpaper. |
| Target monitor | The dropdown lists `auto`, `all`, and every currently connected Hyprland output. `auto` resolves to the focused monitor whenever album art is generated; `all` displays it on every monitor; a named output such as `DP-1` pins it there while other monitors keep their normal Omarchy wallpaper. If a pinned output is unavailable, the next update falls back to the focused output without overwriting the saved selection. |
| Sources | **Music players** (default): every track from a music app (Spotify, Pear Desktop / YouTube Music, Tidal, Cider, Deezer, Rhythmbox, ...), and browser tabs or web apps that report an album. A browser tab playing a video has no album and is ignored. **Any media**: every playing MPRIS player. |
| Artwork | **From player** (default): only the player's own cover, at the largest size its image server offers; nothing is sent to other services. **Highest resolution** (opt-in): look up the original cover on Apple Music, then Deezer, falling back to the player's cover. See [Privacy](#privacy). |
| Crop mode | Fullscreen (center-crop fill), Centered (adjustable percentage of the shortest screen dimension), or Native (original art size, shrunk to fit if larger than the screen) — centered modes letterbox on the theme background color. |
| Artwork size | In Centered mode, choose 10–100% of the screen's shorter side. Defaults to 75%; saves and applies when the slider is released. |
| Show track info | Overlay artist, album, and track title using theme colors and the current Omarchy font. |
| Blur effect | Fullscreen: blur the album art itself. Centered modes: use a blurred, screen-filling copy of the art (dimmed with 30% black) as the backdrop instead of the theme background color. |
| Reset on close | Remove the album-art layer when playback stops or the player closes. When off, the last album art remains visible. |
| Bar placement | Moves the icon to the left, centre, or right section of the Omarchy bar. Left is the default. |

Monitor names come directly from `hyprctl monitors -j`. Open the panel again
after connecting or disconnecting a display to refresh the dropdown.

Removing the widget from the bar (or running `omarchy plugin disable`) disables
both the bar widget and the plugin-owned background layer. The systemd polling
service remains installed but treats the missing bar entry as disabled.

## Artwork resolution

| Source | Typical size |
|--------|--------------|
| Apple Music catalogue (original master) | 3000–4000 px |
| Deezer catalogue | 1900 px |
| Spotify, upgraded from the player's 640 px link | 1000 px |
| Browser / web app players (any service) | 96–150 px |

With **Highest resolution**, the plugin searches Apple Music for the playing
artist and album, then Deezer — also when Apple's cover is smaller than
1400 px, keeping whichever is larger — and only accepts a result whose artist
and album match (ignoring qualifiers such as "(Deluxe Edition)" or
"[Remastered]"). A track the player reports without an album (YouTube Music
does this for singles and music videos) is looked up by artist and track title
instead. If neither has a match, it uses the player's cover,
requesting the largest size from the player's own image server where it knows
how (Spotify, Apple, Deezer, Tidal, YouTube Music). Results are cached per
album, so each album is looked up once.

### Privacy

By default (**From player**) the plugin only downloads the cover from the URL
the player itself provides. **Highest resolution** is opt-in: it sends the
playing artist and album name (or, for a track reported without an album,
the artist and track title; never your account or anything else) to Apple's
public iTunes Search API and, if Apple has no match or only a
small cover, to Deezer's public API.

Covers are accepted only as JPEG, PNG or WebP of at most 25 MB and
10000 × 10000 px, over HTTPS (or HTTP from the player's own URL, never
redirected to plain HTTP). Only images the plugin rendered itself are handed
to the shell's wallpaper layer.

## Troubleshooting

### The widget does not appear

Confirm that Omarchy discovered and enabled it:

```sh
omarchy plugin list | grep emilsall.now-playing-wallpaper
omarchy plugin enable emilsall.now-playing-wallpaper --section left
omarchy restart shell
```

### The widget appears but album art does not

Check that the player shows up over MPRIS. With the default **Music players**
source, a browser or web-app player must also report an album; music apps are
recognised by the name they register (`Identity`), so a music app that isn't
recognised behaves like a browser. Switch **Sources** to **Any media** for it,
or open an issue with its `Identity`:

```sh
playerctl -l
playerctl -p <player> metadata
busctl --user get-property org.mpris.MediaPlayer2.<player> /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2 Identity
```

Then check the dependencies and the user service:

```sh
command -v playerctl jq magick curl
systemctl --user status omarchy-now-playing-wallpaper.service --no-pager
journalctl --user -u omarchy-now-playing-wallpaper.service -n 100 --no-pager
```

The log line for each wallpaper names the size and source of the artwork
used. Run the manual installer again if the service is missing.

### The cover is the wrong edition

Catalogue lookups match on artist and album name. Switch **Artwork** to
**From player** to always use the player's own cover.

### A monitor is missing from the dropdown

Verify that Hyprland sees it, then close and reopen the settings panel:

```sh
hyprctl monitors all
```

## Uninstall

```sh
cd ~/.config/omarchy/plugins/emilsall.now-playing-wallpaper
./uninstall.sh
omarchy plugin remove emilsall.now-playing-wallpaper
```

The uninstall script removes the album-art layer, stops and removes the systemd
user service, removes the theme hook, and clears plugin state and cached art.
It does not modify your Hyprland monitor configuration or Omarchy's packaged
files.

If you already ran `omarchy plugin remove` without `uninstall.sh`, the service
stays installed but inactive (it checks that the plugin still exists). Clean
it up with:

```sh
systemctl --user disable --now omarchy-now-playing-wallpaper.service
rm -f ~/.config/systemd/user/omarchy-now-playing-wallpaper.service \
  ~/.config/omarchy/hooks/theme-set.d/now-playing-wallpaper-theme-hook.sh
systemctl --user daemon-reload
rm -rf ~/.local/state/omarchy/now-playing-wallpaper ~/.cache/omarchy/now-playing-wallpaper
```

## How it works

A small systemd user service polls MPRIS every two seconds through `playerctl`.
It picks a playing player (skipping the `playerctld` proxy and, with the
**Music players** source, browser tabs without an album), and sticks with it
while it keeps playing. On each track change it resolves the best cover as
described above, then uses ImageMagick to render the selected crop, blur, and
track information at the target output's physical dimensions.

The service writes the rendered image path and resolved output to
`active-wallpaper.json`. The plugin's `Service.qml` creates one background-layer
surface per connected screen and shows album art only where that state says it
should, cross-fading new art over the old with the same 420 ms easing as the
Omarchy background switcher. While album art is displayed the service points
Omarchy's background symlink at the rendered art, so the transparent bar picks
dark or light text by sampling the art exactly as it does for normal
wallpapers; the global background layer itself stays on the theme wallpaper so
unselected monitors are untouched. When playback stops (or the plugin is
disabled) the restore goes through `omarchy theme bg set`, which plays the
shell's reveal animation and hands the bar text color back to the theme
wallpaper.

Files it manages:

- `~/.local/state/omarchy/now-playing-wallpaper/` — current layer target, original/theme references, and change-detection state
- `~/.cache/omarchy/now-playing-wallpaper/` — downloaded covers and rendered wallpapers, kept so that an album you come back to appears at once. Files unused for 30 days are removed, and the least recently used go first once the folder passes 500 MB. `lookup/` holds one small file per album looked up
- `~/.config/systemd/user/omarchy-now-playing-wallpaper.service` — installed user service
- `~/.config/omarchy/hooks/theme-set.d/now-playing-wallpaper-theme-hook.sh` — theme hook installed through Omarchy

Settings are stored on the widget entry in `~/.config/omarchy/shell.json`,
using Omarchy's supported user configuration, so they survive plugin and
Omarchy updates. No files under `/usr/share/omarchy` are changed.

## Development

Omarchy's plugin hot-reload does not rebuild QML components that are already
loaded, so after changing `BarWidget.qml`, `Panel.qml` or `Service.qml`, run
`omarchy restart shell`. The background service reloads itself when
`now-playing-wallpaper.sh` changes on disk.

Before committing changes:

```sh
omarchy plugin validate .
bash -n now-playing-wallpaper.sh install.sh uninstall.sh now-playing-wallpaper-theme-hook.sh
git diff --check
```

## Changelog
v1.0.0 - forked from omarchy-spotify-wallpaper 1.4.8: works with any MPRIS player (YouTube Music, Apple Music, Tidal, Deezer, browsers, ...) with a Sources setting, and fetches the highest-resolution cover available (Apple Music originals, then Deezer, then the player's cover at its largest size) with an Artwork setting; the service also finds the widget in the bar's centerBegin / centerEnd sections
v1.0.1 - installing no longer gets stuck when the shell restarts mid-install (the service file is written last, so an interrupted setup is retried)
v1.0.2 - removing the plugin with only `omarchy plugin remove` no longer leaves a service that restarts every 5 seconds forever; the README covers cleaning up after it
v1.0.3 - Native mode shrinks covers larger than the screen instead of cropping them to a slice; when Apple's cover is small (some older albums are only 600 px), Deezer is checked too and the larger cover wins; new screenshots
v1.0.4 - Album art stays cached between plays (30 days, 500 MB) instead of being cleared on every pause, and theme switches no longer discard renders; switching tracks is faster: the blur is computed at reduced resolution (about 4× faster), and tracks from the same album reuse the rendered background and only redraw the text
v1.0.5 - Nothing is installed until you click the setup button in the panel (loading the widget only checks for missing packages); artwork comes from the player by default, and looking covers up on Apple Music and Deezer is opt-in; covers must be JPEG, PNG or WebP under 25 MB and 10000 px, downloads never redirect to plain HTTP, and only wallpapers the plugin rendered reach the shell
v1.0.6 - Covers already in the cache pass the same checks as new ones (older entries are fetched again), local covers are read with a byte and time limit, and only complete transfers are kept
v1.0.7 - Tracks a music app reports without an album (YouTube Music singles and music videos) are no longer skipped by the Music players source; Highest resolution looks them up by artist and track title, and the track info shows just the artist

The changelog of the Spotify-only plugin (v1.0.0–v1.4.8) is in that
[repository](https://github.com/emilsall/omarchy-spotify-wallpaper#changelog).

## Contributors

- **Emil Sall** — original plugin, blur effect, post-install self-setup
- **c8h10n4o2-b** — multi-monitor targeting, configurable bar placement, adjustable artwork size

If you like this plugin, consider buying me a coffee:
https://buymeacoffee.com/emilsall

## License

MIT
