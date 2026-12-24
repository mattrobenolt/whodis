# AGENTS.md

Working notes for AI coding agents in mattrobenolt/whodis.

## What this is

A whois replacement that queries `rdap.org` over HTTP and renders the RDAP JSON
response. Zig 0.17, pre-1.0, the API is a command-line tool.

## Environment

The flake is the tool contract: direnv loads the dev shell, which provides Zig
0.17, `ziglint`, `just`, `actionlint`, `oxfmt`, `pinact`, and `zizmor`. Use
`direnv exec <repo> <command>` for another directory's shell. The justfile is
the command interface: `just test`, `just lint`, `just check`, `just fmt`,
`just run`, `just package`, and `just zon2nix`. CI runs `nix flake check` and
`just check` on Linux (x86_64 and aarch64) and macOS (aarch64).

## Layout

- `src/main.zig`: argv, query loop, exit codes, and stderr messages. It is the
  only file that exits or prints user-facing errors.
- `src/Query.zig`: one argument to a query kind (`domain`, `ip`, `autnum`) and
  its RDAP path. A URL is reduced to its host.
- `src/fetch.zig`: the `baskingspot/http` client, request headers, the
  per-query deadline, redirects, and the 8 MiB response cap.
- `src/rdap.zig`: the RDAP wire model (RFC 9083) and `parse`. Wire names stay
  camelCase. RDAP error responses use the trailing `errorCode`/`title` fields.
- `src/vcard.zig`: jCard parsing for the entity fields the display uses.
- `src/render.zig`: `writePretty` and `writeShort`. The renderer owns layout,
  alignment, relative dates, DNSSEC lines, contact aggregation, and CIDR
  notation. It borrows the parsed object and writes to a caller-owned writer.
- `src/date.zig`: thin `zeit` calls for RFC 3339 parsing and UTC day
  formatting, plus relative distances and expiration urgency.
- `src/color.zig`: the ANSI palette and the `NO_COLOR`/`CLICOLOR_FORCE` decision.
- `src/stdio.zig`: the buffered process streams through `stdx.stdio`.

## Behavior rules

- The default server is `https://rdap.org`. rdap.org redirects plain `http://`
  to HTTPS, so starting on HTTPS saves one hop. `--server` still accepts
  `http://rdap.org` and follows the redirect.
- No retries on HTTP status and no background requests. Surface an HTTP error
  with its status, reason, RDAP error detail, and `Retry-After` when present.
- A reused connection that the peer closed without a TLS close_notify arrives
  as `ReadFailed` with an `UnexpectedEof` cause. `fetch.zig` reconnects and
  retries the GET once. A 404 whose body cannot be read keeps its status line
  and reports the HTTP error with an empty body.
- `--json` prints the response body untouched. The pretty and short paths are
  the only ones that parse.
- Pretty output skips RDAP notices (the long terms-of-service block) and the
  "last update of RDAP database" event. `--json` keeps both.
- Tests must cover parsing, classification, and rendering without the network.
  Keep function bodies under 70 lines and use the project's names (`fetch`,
  `render`, `rdap`) instead of new labels.

## Dependencies

`baskingspot/cli`, `baskingspot/stdx`, and `baskingspot/testingx` are pinned to
release tarballs in `build.zig.zon`, and `zeit` is pinned to the v0.10.0 tag.
`baskingspot/http` is pinned to a git revision because the unified `http.tls`
client is newer than the released v0.8.2 tarball, whose TLS module has a
different import name (`http_tls`) and older dependencies. Replace the git pin
only together with the matching client setup and a regenerated
`build.zig.zon.nix` (`just zon2nix`).

`zeit`'s ISO 8601 parser is lenient: `2025-02-29` rolls to March 1, and a
missing zone is treated as UTC. That is acceptable for registry event dates.
Do not add validation for those cases unless a registry sends broken dates.

## Rules

- Commit messages are one line, `area: summary`, and every commit is signed.
  Do not rewrite pushed history.
- Gate commands on their exit codes, and claim only what you ran.
- Format with `ziglint fmt`, `nix fmt`, `oxfmt`, and `just --fmt`. `just fmt`
  runs all four.
- Add tools to the flake, never to a global install.
- Add a `CHANGELOG.md` bullet under `## [Unreleased]` when a user can notice a
  change: a flag, output, behavior, or a dependency that changes the build.
- Releases are tags. Do not create a tag without Matt's approval. See
  `RELEASING.md`.
