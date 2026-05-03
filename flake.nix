{
  description = "Zig Dev Environment";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux"; # Adjust to "aarch64-linux" if on ARM
      pkgs = import nixpkgs { inherit system; };
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        buildInputs = with pkgs; [
          zig
          zls
          
          # Common Utils
          git
          pkg-config
        ];

        shellHook = ''
          echo "🚀 Welcome to your Arch-Nix Dev Shell!"
          echo "Available: zig"
        '';
      };
    };
}
