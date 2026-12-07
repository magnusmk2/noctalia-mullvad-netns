# Mullvad Namespace

Control the Chrome-only Mullvad WireGuard namespace from the bar. Pick any
Mullvad relay from a country, city and server tree, keep favourites, measure
latency on demand, and change DNS, failover and multihop without a terminal.

## Plugin

| Field | Value |
| --- | --- |
| ID | `magnus/mullvad-netns` |
| Entries | bar widget: `status`; panel: `picker` |

Open the panel from a keybind or script:

```sh
noctalia msg panel-toggle magnus/mullvad-netns:picker
```

Pass `locations`, `favourites` or `settings` as a second argument to open a
specific view.

## Plugin API level

`plugin_api = 43` because the panel uses the `surface_container` colour role,
which the official validator accepts only from API 43. Other features used
(`ui.scroll`, `ui.select`, `ui.input`, `ui.toggle`, `noctalia.readFileAsync`,
`noctalia.runAsync`, `noctalia.pluginDataDir`, `panel.setNeedsFrameTick`) were
not checked individually against the API 32 boundary; since 43 is required
anyway, they do not lower it.

## Requirements

This plugin is only the front end. The backend must be installed first, from
the project repository, with its installer:

```sh
sudo ./install.sh
```

The installer copies `/usr/local/sbin/mullvad-netns`, writes a sudoers rule
that lets your user run exactly that program without a password, imports your
Mullvad device key, and downloads the relay list to
`/var/lib/mullvad-netns/relays.tsv`. The plugin runs
`sudo -n /usr/local/sbin/mullvad-netns <command>` and nothing else, and it
only builds commands from validated relay names, locations and a fixed list of
settings. `sudo` runs the backend, and `ping` (iputils) must be on `PATH` for
latency measurements.

## Upgrading from 1.x

After copying the new files over a running 1.x plugin, disable and enable it once
(`noctalia msg plugins disable magnus/mullvad-netns`, then `... enable ...`), or
restart Noctalia. Hot reload alone keeps the old panel size and can show raw
translation keys. Verified in the end-to-end container test.

## Usage

Add the **Mullvad Namespace** widget (`status`) to a bar.

- **Bar widget:** a shield glyph and the short server label, for example
  `NL-AMS-004`, or `IE→NL` for multihop. Red means the tunnel is not passing
  traffic, and the focused Chrome window can override the state (leaking or
  direct windows). Hover for server, city, exit IP, health, handshake, DNS and
  failover. Click opens the panel. Scroll cycles through your favourite
  servers, or through the current city when you have none.
- **Header card:** the connected server, exit IP, health and handshake age,
  with Connect or Disconnect, Reconnect and Check.
- **Locations:** search country, city or server, filter by owned servers,
  inactive servers and provider, and connect at country, city or server level.
  The star adds a server, city or country to Favourites. DAITA is shown as
  information only. **Measure latency** (per city) pings that city's active
  servers, four at a time, and keeps the results for 10 minutes. The bolt
  button connects to the fastest measured server. Nothing is pinged until you
  ask.
- **Favourites:** your starred servers, cities and countries, and the last five
  connections.
- **Settings:** DNS (AdGuard on the LAN, Mullvad, or Mullvad blocking with
  ads, trackers, malware, adult content, gambling and social media),
  failover on or off and its scope, multihop (entry server plus the current or
  a chosen exit), the relay list age with a Refresh button, and a diagnostics
  button that shows the output of `check`.

Favourites and recent connections are saved in the plugin's data directory and
survive restarts.

## Settings

- **Opaque background** (default on): draws the panel on a solid surface so it
  stays readable over a translucent panel. Turn it off to let the panel show
  through.

## Permissions and privacy

- Runs `sudo -n /usr/local/sbin/mullvad-netns ...` with an argument list, never
  through a shell, and `ping -c1 -W1 -n <relay address>`.
- Reads `/run/mullvad-netns/status`, `/var/lib/mullvad-netns/settings`,
  `/var/lib/mullvad-netns/relays.tsv` and `$XDG_RUNTIME_DIR/mullvad-window`.
  None of them holds a key or other secret.
- The relay list is fetched by the backend from `api.mullvad.net` (a public
  list, no account needed). Pings go from the host to the relay addresses in
  that list, outside the tunnel. The plugin itself makes no network requests.
