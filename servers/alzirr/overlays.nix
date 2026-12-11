{ nixpkgs-ghc864 }:
[
  (self: super:
    let
      legacyPkgs = import nixpkgs-ghc864 {
        inherit (self.stdenv.hostPlatform) system;
        overlays = [ ];
      };
      ghc864 = self.callPackage legacyPkgs.haskell.compiler.ghc864.override { };
    in
    {
      haskell = super.haskell // {
        compiler = super.haskell.compiler // { inherit ghc864; };
      };
    })
]
