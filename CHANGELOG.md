# Changelog

All notable changes to whodis are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed

- Dependencies: `stdx` v0.11.0 (terminal styling through `stdx.term`),
  `testingx` v0.7.0, and `http` v0.9.0 from its release tarball.

## [0.1.0] - 2026-12-27

### Added

- Domain, IP address, AS number, and URL queries through `rdap.org`.
- Pretty report with aligned fields, relative dates, DNSSEC details, contact
  roles, and optional ANSI color.
- `--short` tab-separated summary and `--json` raw RDAP output.
- `--server`, `--timeout`, `--color`, and `--no-color` options.
- RFC 3339 parsing and UTC date formatting through `zeit` v0.10.0.
