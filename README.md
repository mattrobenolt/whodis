# whodis

A prettier whois, backed by RDAP over HTTP.

`whodis` sends every query to [rdap.org](https://rdap.org). rdap.org redirects
to the authoritative registry's RDAP service, which answers with structured
JSON ([RFC 9083](https://www.rfc-editor.org/rfc/rfc9083)). `whodis` lays that
record out for a terminal, prints the raw JSON on request, and accepts domains,
IP addresses, AS numbers, and URLs.

## Show me

```console
$ whodis example.com
  example.com  domain

  registrar    RESERVED-Internet Assigned Numbers Authority (IANA 376)
  registered   1995-08-14 (31 years ago)
  expires      2027-08-13 (in 231 days)
  updated      2026-08-14 (4 months ago)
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

A color terminal gets dim labels, bold names, colored contact links, and an
expiration date colored by urgency. The palette honors `NO_COLOR`,
`CLICOLOR_FORCE`, and `TERM=dumb`, and `--color` overrides it.

## Queries

One invocation accepts any number of queries. `whodis` tells them apart from
their shape:

- Domain: `example.com`, `example.co.uk`, `xn--bcher-kva.example`. Case and a
  trailing dot are folded.
- IP address: `1.1.1.1`, `2001:4860:4860::8888`.
- AS number: `AS13335`, `as13335`, or `13335`.
- URL: `https://example.com/path?q=1`. The host becomes the domain query.

Multiple queries run one after another. Pretty output separates them with a
blank line, `--short` prints one line each, and `--json` prints one JSON
document after another for `jq` or another streaming parser.

## Output

- Default: the pretty report shown above. The fields are aligned, events read
  in a stable order, and each expiration carries the distance from today.
- `--short`: one tab-separated line per query, with `key=value` fields:

  ```console
  $ whodis --short example.org
  example.org	registrar=ICANN	expires=2027-08-30	nameservers=katelyn.ns.cloudflare.com,mitch.ns.cloudflare.com
  ```

- `--json`: the raw RDAP response body with chrome removed from the ends, ready
  for `jq`. No field is added, dropped, or renamed.

## Options

```console
whodis: a prettier whois, backed by RDAP over HTTP

usage: whodis [options] <query>...

  <query>  A domain name, IP address, AS number, or URL.

options:
  -j, --json             print the raw RDAP JSON response
  -s, --short            print one tab-separated line per query
      --server <url>     RDAP bootstrap base (default: https://rdap.org)
  -t, --timeout <secs>   request timeout in seconds (default: 20)
      --color <when>     colorize output: auto, always, never (default: auto)
      --no-color         same as --color=never
  -h, --help             show this help
  -V, --version          show the version
```

The exit code is 0 when every query succeeded, 1 when a query failed, and 2
for a usage error.

## Install

```sh
nix run github:mattrobenolt/whodis -- example.com
```

Or build it in the dev shell:

```sh
direnv allow
zig build
./zig-out/bin/whodis example.com
```

`nix build .#whodis` builds the Nix package at `result/bin/whodis`.

## How it works

- `rdap.org` answers plain `http://` requests with a redirect to HTTPS, so the
  default base is `https://rdap.org`. The client follows rdap.org's redirect to
  the registry, then the registry's own redirects.
- The HTTP client is `baskingspot/http` with TLS from `baskingspot/tls`. It
  uses the platform trust store and offers HTTP/2 with an HTTP/1.1 fallback.
- A response body is capped at 8 MiB. A 429 response prints the server's
  `Retry-After` value.
- RDAP JSON maps to the model in `src/rdap.zig`. Unknown fields are ignored so
  a newer registry profile still renders.

## Development

The flake is the tool contract. `direnv allow` activates the shell with Zig
0.17, `ziglint`, `just`, and the lint tools. `just` lists the recipes:

- `just test` runs the unit tests, checks formatting and lint through `ziglint`,
  and compiles the binary.
- `just check` runs `just test` and the repository lint: `nix fmt -- --ci`,
  `oxfmt`, `actionlint`, `zizmor`, and `just --fmt --check`.
- `just package` builds `.#whodis`.
- `just zon2nix` regenerates `build.zig.zon.nix` after a dependency change.

The `http` dependency is pinned to a `baskingspot/http` revision because the
current `http.tls` client is newer than the v0.8.2 tarball. `zeit` v0.10.0
handles RFC 3339 parsing and UTC date formatting. `baskingspot/cli`,
`baskingspot/stdx`, and `baskingspot/testingx` use their release tarballs.

## License

MIT. See [LICENSE](LICENSE).
