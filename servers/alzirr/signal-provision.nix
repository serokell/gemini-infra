{ config, inputs, lib, pkgs, ... }:
let
  name = "signal-provision";
  tokenDir = "/run/secrets/signal-provision-api";
  tokenFile = "${tokenDir}/token";
in
{
  imports = [ inputs.signal-provision.nixosModules.default ];

  services.signal-provision = {
    enable = true;
    avdName = "signal-test-v2";
    stateDir = "/var/lib/signal-provision";
    admin-control = {
      enable = true;
      port = 8554;
    };
    emulator = {
      cores = 2;
      memory = 2048;
    };
    api = {
      inherit tokenFile;
      tokenProviders = [ "vault-signal-provision-secrets.service" ];
    };
  };

  vault-secrets.secrets.${name} = {
    environmentKey = null;
    services = [ ];
    group = "root";
  };

  systemd.services."${name}-secrets" = {
    # Signal Provision reserves the signal-* prefix for its own dependencies.
    aliases = [ "vault-signal-provision-secrets.service" ];
    path = [ pkgs.python3 ];
    script = lib.mkForce ''
      exec ${lib.getExe pkgs.bash} ${lib.escapeShellArgs [
        "${./signal-provision/fetch-token.sh}"
        "passwords/data/chatfusion/signal-provision"
        tokenFile
        (toString config.vault-secrets.secrets.${name}.loginRetries)
        "${./signal-provision/validate-token.py}"
      ]}
    '';
  };
}
