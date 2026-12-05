{
  description = "Homelab development environment: Ansible, and the apps in apps/";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nixpkgs-ai.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs, nixpkgs-ai }: let
    aiPkgs = import nixpkgs-ai {
      system = "x86_64-linux";
      config.allowUnfreePredicate = pkg: nixpkgs-ai.lib.getName pkg == "claude-code";
    };
  in {
    packages.x86_64-linux.ai-dev = aiPkgs.buildEnv {
      name = "ai-dev";
      paths = with aiPkgs; [
        bun
        claude-code
        codex
        gcc
        gh
        git
        gnumake
        go
        pkg-config
        ripgrep
      ];
      pathsToLink = [ "/bin" ];
    };

    devShells.aarch64-darwin.default = nixpkgs.legacyPackages.aarch64-darwin.mkShell {
      packages = with nixpkgs.legacyPackages.aarch64-darwin; [
        ansible  
        ansible-lint 
        python3  
        python3Packages.pip  
      ];
      shellHook = ''
        echo "Ansible dev shell ready! (the apps in apps/ need Xcode, not this)"
      '';
    };
  };
}
