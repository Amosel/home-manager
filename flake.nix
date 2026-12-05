{
  description = "Amos's dotfiles";

  # inputs are other flakes you use within your own flake, dependencies
  # if you will
  inputs = {
    # unstable has the 'freshest' packages you will find, even the AUR
    # doesn't do as good as this, and it's all precompiled.
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    hermes-agent.url = "github:NousResearch/hermes-agent";
    # Used only for restic: 0.20.0 is the first release whose B2 backend can log
    # in with keys made by the v4 API (restic#5741). Pinned to a commit for now;
    # drop this once the main nixpkgs input has restic >= 0.20.0.
    nixpkgs-restic.url = "github:nixos/nixpkgs/0239e8531fa85b5e6c75eb4bac462c20a9aae230";
  };

  # In this context, outputs are mostly about getting home-manager what it
  # needs since it will be the one using the flake
  outputs = { nixpkgs, home-manager, hermes-agent, nixpkgs-restic, ... }: {
    homeConfigurations = {
      "amoselmaliah" = home-manager.lib.homeManagerConfiguration {
        # darwin is the macOS kernel and aarch64 means ARM, i.e. apple silicon
        pkgs = nixpkgs.legacyPackages.aarch64-darwin;
        extraSpecialArgs = { inherit hermes-agent nixpkgs-restic; };
        modules = [ ./home.nix ];
      };
    };
  };
}
