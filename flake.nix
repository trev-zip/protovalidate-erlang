{
  description = "protovalidate and CEL for Erlang, Elixir and Gleam";

  nixConfig = {
    extra-substituters = [
      "https://nix.trev.zip"
    ];
    extra-trusted-public-keys = [
      "trev:I39N/EsnHkvfmsbx8RUW+ia5dOzojTQNCTzKYij1chU="
    ];
  };

  inputs = {
    systems.url = "github:spotdemo4/systems";
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    trevpkgs = {
      url = "github:spotdemo4/trevpkgs";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # CEL's conformance tests, which cel_expr runs
    cel-conformance = {
      url = "github:cel-expr/cel-conformance";
      flake = false;
    };
    # protovalidate's rules and conformance tests, which protovalidate runs
    protovalidate = {
      url = "github:bufbuild/protovalidate";
      flake = false;
    };
  };

  outputs =
    {
      self,
      trevpkgs,
      cel-conformance,
      protovalidate,
      ...
    }:
    trevpkgs.libs.mkFlake (
      system: pkgs: {

        # nix develop [#...]
        devShells = {
          default = pkgs.mkShell {
            shellHook = pkgs.trev.shellhook.ref;
            # cel_expr's conformance tests read cel-conformance, and its protos' descriptors, from here
            env = {
              CEL_CONFORMANCE = "${cel-conformance}";
              CEL_CONFORMANCE_DESCRIPTORS = "${self.packages.${system}.cel_expr.celConformanceDescriptors}";
              # protovalidate/test/proto/generate.sh reads buf/validate/validate.proto from here
              PROTOVALIDATE = "${protovalidate}";
              # the re2 package, so that CEL_EXPR_REGEX=re2 runs the tests on RE2
              ERL_LIBS = "${self.packages.${system}.erlang-re2}/lib/erlang/lib";
            };
            packages = with pkgs; [
              # erlang
              beamMinimal29Packages.erlang
              beamMinimal29Packages.rebar3
              erlfmt
              erlang-language-platform

              # gleam and elixir bindings
              gleam
              beamMinimal29Packages.elixir
              beamMinimal29Packages.expert

              # protobuf
              protobuf
              buf

              # benchmarks
              go

              vscode-json-languageserver # json
              yaml-language-server # yaml
              tombi # toml
              oxfmt # format

              # nix
              nixd
              nixfmt

              # util
              treefmt
              trev.bumper
            ];
          };

          bump = pkgs.mkShell {
            packages = with pkgs; [
              trev.bumper
            ];
          };

          release = pkgs.mkShell {
            packages = with pkgs; [
              trev.flake-release
            ];
          };

          update = pkgs.mkShell {
            packages = with pkgs; [
              trev.renovate
              # the gleam manager updates cel_expr/manifest.toml and protovalidate/manifest.toml
              # with it
              gleam
              # postUpgradeTasks update the Go modules' vendorHash with it
              nix-update
            ];
          };

          vulnerable = pkgs.mkShell {
            packages = with pkgs; [
              trev.go-over # gleam
              flake-checker # nix
              zizmor # actions
            ];
          };
        };

        # nix build [#...]
        packages = {
          cel_expr = pkgs.callPackage ./cel_expr { celConformance = cel-conformance; };
          # the re2 package's NIF, for cel_expr's opt-in re2 regex backend
          erlang-re2 = pkgs.callPackage ./cel_expr/re2.nix { };
          protovalidate-conformance = pkgs.callPackage ./protovalidate/conformance.nix {
            protovalidateSrc = protovalidate;
          };
          protovalidate = pkgs.callPackage ./protovalidate {
            inherit (self.packages.${system}) cel_expr;
          };
          # nix run .#bench: the benchmarks, beside protovalidate-go and cel-go's
          bench = pkgs.callPackage ./bench {
            inherit (self.packages.${system}) cel_expr protovalidate erlang-re2;
            protovalidateSrc = protovalidate;
          };
        };

        # nix fmt
        formatter = pkgs.treefmt.withConfig {
          configFile = ./treefmt.toml;
          runtimeInputs = with pkgs; [
            buf
            erlfmt
            gleam
            beamMinimal29Packages.elixir
            go
            nixfmt
            oxfmt
          ];
        };

        # nix flake check
        checks =
          let
            # A directory's checks.nix, whose checks are named after the group: lint in the
            # cel_expr group is cel_expr-lint.
            callChecks = path: pkgs.trev.libs.callChecks path { inherit self; };
          in
          pkgs.trev.libs.mkChecks {
            cel_expr = callChecks ./cel_expr;
            protovalidate = pkgs.trev.libs.callChecks ./protovalidate {
              inherit self;
              protovalidateSrc = protovalidate;
            };
            bench = callChecks ./bench;

            # Elixir calls the packages' Erlang modules directly: a Mix project that does.
            elixir = pkgs.callPackage ./elixir {
              inherit (self.packages.${system}) cel_expr protovalidate;
            };

            nix = {
              root = ./.;
              filter = file: file.hasExt "nix";
              packages = with pkgs; [
                nixfmt
              ];
              script = ''
                nixfmt --check "$file"
              '';
            };

            actions-fj = {
              root = ./.forgejo/workflows;
              filter = file: file.hasExt "yaml";
              packages = with pkgs; [
                forgejo-runner
                zizmor
              ];
              script = ''
                forgejo-runner validate --workflow --path "$file"
                zizmor --offline "$file"
              '';
            };

            renovate-fj = {
              root = ./.forgejo;
              files = ./.forgejo/renovate.jsonc;
              packages = with pkgs; [
                trev.renovate
              ];
              script = ''
                renovate-config-validator renovate.jsonc
              '';
            };

            config = {
              root = ./.;
              # Gleam writes its manifests.
              filter =
                file:
                file.hasExt "json"
                || file.hasExt "jsonc"
                || file.hasExt "yaml"
                || (file.hasExt "toml" && file.name != "manifest.toml")
                || file.hasExt "md";
              packages = with pkgs; [
                oxfmt
              ];
              script = ''
                oxfmt --check
              '';
            };
          };
      }
    );
}
