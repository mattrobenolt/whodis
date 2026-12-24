# whodis: a prettier whois, backed by RDAP over HTTP. `just --list` shows the recipes.

[private]
default:
    @just --list

[doc("Unit tests, ziglint formatting, and lint")]
[group("test")]
test *ARGS:
    zig build test --summary all -- {{ ARGS }}

[doc("Run the binary. Arguments pass through: `just run --short example.com`")]
[group("dev")]
run *ARGS:
    zig build run -- {{ ARGS }}

[doc("The gate: unit tests and the repository lint")]
[group("ci")]
check: test lint

[doc("Lint Nix, Markdown, actions, and this justfile")]
[group("lint")]
lint:
    ziglint
    ziglint fmt --check src build.zig build.zig.zon
    nix fmt -- --ci
    oxfmt --check README.md AGENTS.md CHANGELOG.md RELEASING.md .github
    actionlint
    zizmor .
    just --fmt --check

[doc("Format everything lint checks")]
[group("lint")]
fmt:
    ziglint fmt src build.zig build.zig.zon
    nix fmt
    oxfmt README.md AGENTS.md CHANGELOG.md RELEASING.md .github
    just --fmt

[doc("Build the Nix package and report its version")]
[group("test")]
package:
    nix build .#whodis --print-build-logs
    ./result/bin/whodis --version

[doc("Regenerate build.zig.zon.nix after changing build.zig.zon")]
[group("dev")]
zon2nix:
    nix run github:jcollie/zon2nix#zon2nix -- --17 --nix=build.zig.zon.nix build.zig.zon

[doc("Lint this tree with the ziglint on PATH")]
[group("dev")]
ziglint *ARGS:
    ziglint {{ ARGS }}
