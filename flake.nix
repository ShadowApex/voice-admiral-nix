{
  description = "Voice Admiral: whisper.cpp + pi + Piper/KittenTTS voice assistant service";

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
  };

  outputs =
    inputs:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      byNameDir = ./pkgs/by-name;

      # Packages live in pkgs/by-name/<prefix>/<name>/package.nix
      # (the nixpkgs by-name layout) and are picked up generically here.
      listByName = builtins.concatMap (
        prefix:
        builtins.map (pkg: byNameDir + "/${prefix}/${pkg}/package.nix") (
          builtins.attrNames (builtins.readDir (byNameDir + "/${prefix}"))
        )
      ) (builtins.attrNames (builtins.readDir byNameDir));

      byNameOverlay =
        final: prev:
        builtins.listToAttrs (
          builtins.map (p: {
            name = baseNameOf (dirOf p);
            value = final.callPackage p { };
          }) listByName
        );

      # The KittenTTS2 model assets carry a community (unfree) license, so
      # this flake opts into unfree packages for its own package set.
      pkgsFor =
        system:
        import inputs.nixpkgs {
          inherit system;
          config.allowUnfree = true;
          overlays = [ byNameOverlay ];
        };

      byNameFor =
        system:
        let
          pkgs = pkgsFor system;
          names = builtins.map (p: baseNameOf (dirOf p)) listByName;
        in
        builtins.listToAttrs (
          builtins.map (n: {
            name = n;
            value = pkgs.${n};
          }) names
        );

      # Instantiate the NixOS module with the service enabled to prove the
      # module and systemd user unit evaluate cleanly.
      moduleEval =
        system: serviceConfig:
        (inputs.nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            ./nixos/modules/voice-admiral.nix
            {
              nixpkgs.config.allowUnfree = true;
              nixpkgs.overlays = [ byNameOverlay ];
              services.voice-admiral = {
                enable = true;
                debug = true;
              }
              // serviceConfig;
            }
          ];
        }).config.systemd.user.services.voice-admiral;
    in
    {
      overlays.default = byNameOverlay;

      nixosModules.default = ./nixos/modules/voice-admiral.nix;
      nixosModules.voice-admiral = ./nixos/modules/voice-admiral.nix;

      packages = builtins.listToAttrs (
        builtins.map (system: {
          name = system;
          value = byNameFor system // {
            default = (byNameFor system).voice-admiral;
          };
        }) systems
      );

      checks = builtins.listToAttrs (
        builtins.map (system: {
          name = system;
          value =
            let
              pkgs = pkgsFor system;
              svc = moduleEval system { };
              kittenSvc = moduleEval system {
                ttsBackend = "kitten";
                kitten.voice = "Bella";
              };
              legacySvc = moduleEval system {
                ttsBackend = "kitten";
                voice = "Bella";
              };
            in
            {
              module-eval = pkgs.runCommand "voice-admiral-checks" { } ''
                # Forcing evaluation of the instantiated module options below is the
                # actual check; the derivation just records that it succeeded.
                test "${svc.description}" = "Voice Admiral voice assistant"
                test "${svc.serviceConfig.ExecStart}" = "${pkgs.voice-admiral}/bin/voice-admiral"
                test -x "${pkgs.voice-admiral}/bin/voice-admiral"
                test "${svc.environment.VOICE_ADMIRAL_TTS_BACKEND}" = piper
                test "${svc.environment.VOICE_ADMIRAL_WAKE_SILENCE_END}" = 1
                test "${svc.environment.VOICE_ADMIRAL_BARGE_IN}" = true
                awk -v s="${svc.environment.VOICE_ADMIRAL_BARGE_IN_DELAY}" 'BEGIN{exit !(s+0 == 3)}'
                awk -v s="${svc.environment.VOICE_ADMIRAL_BARGE_IN_MIN_SPEECH}" 'BEGIN{exit !(s+0 == 0.5)}'
                test -n "${svc.environment.VOICE_ADMIRAL_PIPER_MODEL}"
                test "${kittenSvc.environment.VOICE_ADMIRAL_TTS_BACKEND}" = kitten
                test "${kittenSvc.environment.VOICE_ADMIRAL_VOICE}" = Bella
                test "${kittenSvc.environment.VOICE_ADMIRAL_TTS_ASSETS_DIR}" = "${pkgs.kitten-tts-2-model}"
                # The pre-split flat option names must still resolve.
                test "${legacySvc.environment.VOICE_ADMIRAL_VOICE}" = Bella
                touch "$out"
              '';
            };
        }) [ "x86_64-linux" ]
      );
    };
}
