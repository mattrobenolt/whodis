# whodis

A prettier whois, backed by RDAP over HTTP.

`whodis` sends the query to [rdap.org](https://rdap.org), which redirects to
the registry's RDAP service. The registry answers with JSON (RFC 9083), so the
display can do more than port 43 whois. It shows aligned fields, an expiry
countdown, DNSSEC details, typed contacts, and a source URL.

```console
$ whodis example.com
  example.com  domain

  registrar    RESERVED-Internet Assigned Numbers Authority (IANA 376)
  registered   1995-08-14 (31 years ago)
  expires      2027-08-13 (in 228 days)
  updated      2026-08-14 (5 months ago)
  status       client delete prohibited
               client transfer prohibited
               client update prohibited
  dnssec       signed
               key tag 2371, algorithm 13, digest type 2
               digest C988EC423E3880EB8DD8A46FE06CA230EE23F35B578D64E78B29C3E1C83D245A
  nameservers  ELLIOTT.NS.CLOUDFLARE.COM
               HERA.NS.CLOUDFLARE.COM
  handle       2336799_DOMAIN_COM-VRSN

  via https://rdap.verisign.com/com/v1/domain/example.com
```

Domains, IPv4 and IPv6 addresses, AS numbers (`AS13335` or `13335`), and URLs
work. A URL is reduced to its host. Several queries run in one invocation. On
a color terminal, labels are dim, contact links are colored, and an expiration
changes color as the date gets close. `NO_COLOR`, `CLICOLOR_FORCE`, and
`TERM=dumb` are honored.

## Install

```sh
brew install --cask mattrobenolt/stuff/whodis    # macOS
nix profile add github:mattrobenolt/whodis       # macOS or Linux
```

Or build it with the dev shell's Zig 0.17 toolchain:

```sh
direnv allow
zig build -Doptimize=fast    # writes zig-out/bin/whodis
```

## Usage

```console
whodis example.com
whodis 1.1.1.1 2001:4860:4860::8888
whodis AS15169
whodis https://example.com/foo?bar=1
whodis --short google.com
whodis --json example.com | jq .status
```

`--short` prints one tab-separated line per query:

```console
$ whodis --short example.org
example.org	registrar=ICANN	expires=2027-08-30	nameservers=katelyn.ns.cloudflare.com,mitch.ns.cloudflare.com
```

`--json` prints the raw RDAP response body for another program. Every field
stays as the registry sent it. The pretty and short views leave out RDAP
notices; the JSON keeps them.

| flag                     | description                                      |
| ------------------------ | ------------------------------------------------ |
| `-j`, `--json`           | print the raw RDAP JSON response                 |
| `-s`, `--short`          | print one tab-separated line per query           |
| `--server <url>`         | RDAP bootstrap base (default `https://rdap.org`) |
| `-t`, `--timeout <secs>` | request timeout in seconds (default 20)          |
| `--color <when>`         | `auto`, `always`, or `never` (default `auto`)    |
| `--no-color`             | same as `--color=never`                          |
| `-h`, `--help`           | show help                                        |
| `-V`, `--version`        | show the version                                 |

Exit status is 0 when every query succeeds, 1 when a query fails, and 2 for a
usage error.

## How it works

`rdap.org` answers plain `http://` with a redirect to HTTPS, so the default
base is `https://rdap.org`. The client follows rdap.org's redirect and any
redirects from the registry. It is `baskingspot/http` with TLS from
`baskingspot/tls`, using the platform trust store and HTTP/2 when the peer
negotiates it.

Response bodies are capped at 8 MiB. A 429 prints the server's `Retry-After`
value when it sends one. Unknown RDAP fields are ignored, so a newer registry
profile still renders.

## Development

The flake provides Zig 0.17, `ziglint`, `just`, and the lint tools. `just`
lists the recipes:

- `just test` runs the unit tests, checks formatting and lint through `ziglint`,
  and compiles the binary.
- `just check` runs `just test` plus the repository lint.
- `just package` builds `.#whodis`.
- `just zon2nix` regenerates `build.zig.zon.nix` after a dependency change.

`zeit` v0.10.0 handles RFC 3339 parsing and UTC date formatting.
`baskingspot/http` is pinned to a revision because the unified `http.tls`
client is newer than the v0.8.2 tarball; the other baskingspot packages use
their release tarballs.

## License

MIT. See [LICENSE](LICENSE).
