# whodis for `nix run github:mattrobenolt/whodis`.
#
# The Zig dependencies come from build.zig.zon.nix (`just zon2nix` regenerates
# it after a dependency bump), so the build needs no network. The version is
# read from build.zig.zon.
{
  lib,
  stdenv,
  callPackage,
  zig_0_17,
}:
let
  version = lib.head (
    builtins.match ''[ ]*\.version = "([^"]+)".*'' (
      lib.findFirst (line: lib.hasInfix ".version = " line) "" (
        lib.splitString "\n" (builtins.readFile ../build.zig.zon)
      )
    )
  );
  zigPackages = callPackage ../build.zig.zon.nix { };
in
stdenv.mkDerivation {
  pname = "whodis";
  inherit version;
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../build.zig
      ../build.zig.zon
      ../src
    ];
  };
  nativeBuildInputs = [ zig_0_17.hook ];
  zigBuildFlags = [
    "-Doptimize=fast"
    "-Dversion=${version}"
    "--system"
    "${zigPackages}"
  ];
  meta = {
    description = "A prettier whois, backed by RDAP over HTTP";
    homepage = "https://github.com/mattrobenolt/whodis";
    license = lib.licenses.mit;
    mainProgram = "whodis";
    platforms = lib.platforms.unix;
  };
}
