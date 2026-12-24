# Changelog

All notable changes to whodis are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed

- RDAP timestamp parsing and UTC date formatting now use `zeit` v0.10.0.

## [0.1.0] - 2026-12-24

### Added

- Domain, IP address, AS number, and URL queries through `rdap.org`.
- Pretty report with aligned fields, relative dates, DNSSEC details, contact
  roles, and optional ANSI color.
- `--short` tab-separated summary and `--json` raw RDAP output.
- `--server`, `--timeout`, `--color`, and `--no-color` options.
