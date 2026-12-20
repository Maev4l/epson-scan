# epson-scanner

`escan` is a small command-line tool that scans from an **Epson Stylus Photo PX710W**
(sold as Artisan 710 in the US) over Wi-Fi, with no Epson driver installed.

The printer does not support AirScan/eSCL, so macOS cannot scan from it natively. It
does accept Epson's proprietary network scan protocol on TCP port 1865, and `escan`
speaks that protocol directly.

## Install

Requires Go 1.27+ (per `go.mod`).

```sh
make build      # builds packages/escan/bin/escan
make install    # or: installs escan into $(go env GOPATH)/bin
```

## Usage

```sh
escan info                                  # check the scanner is reachable
escan scan                                  # A4, 300 dpi, color -> scan-<date>-<time>.pdf
escan scan letter.pdf --paper letter
escan scan photo.jpg --dpi 600 --paper full
escan scan doc.png --mode gray --dpi 150
escan scan card.pdf --width 85 --height 55  # custom area from the top-left corner, in mm
```

| Flag        | Default             | Notes                                               |
| ----------- | ------------------- | --------------------------------------------------- |
| `--host`    | `EPSONPX710W.local` | Bonjour name or IP address of the printer           |
| `--dpi`     | `300`               | 75, 150, 300, 600, 1200 or 2400                     |
| `--mode`    | `color`             | `color` or `gray`                                   |
| `--paper`   | `a4`                | `a4`, `a5`, `a6`, `letter`, `full` (whole glass)    |
| `--width`/`--height` | –          | custom area in mm, overrides `--paper`              |
| `--gamma`   | `2.2`               | applied by the scanner; `1.0` gives linear data     |
| `--quality` | `85`                | JPEG quality for `.jpg` and `.pdf`                  |
| `--timeout` | `2m`                | per network exchange                                |

The output format follows the file extension: `.pdf`, `.jpg`/`.jpeg` or `.png`.
Press Ctrl-C to stop a scan: the scanner is told to cancel and nothing is saved
(exit code 130).

Settings can also come from `~/.config/escan/config.yaml` (same keys as the flags,
e.g. `host: 192.168.1.35`) or `ESCAN_*` environment variables (e.g. `ESCAN_HOST`).
Flags win over the environment, which wins over the file.

Whole-glass scans at 1200/2400 dpi are held in memory before saving (about 1.7 GB of
RGB data at 2400 dpi); prefer a smaller area at those resolutions.

## Development

```sh
make test
make lint
```

Unit tests use a scripted fake scanner, so no hardware is needed. See `CLAUDE.md` for
the protocol and architecture notes.
