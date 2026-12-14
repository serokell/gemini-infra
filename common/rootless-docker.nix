{ config, lib, pkgs, ... }: let
  runtimeDir = "/run/user/${builtins.toString config.users.users.rootless-docker.uid}";
  DOCKER_HOST = "unix://${runtimeDir}/docker.sock";
in {
  virtualisation.docker = {
    rootless = {
      package = pkgs.docker_29;
      enable = true;
      setSocketVariable = true;
      daemon.settings = {
        storage-driver = "overlay2";
        log-level = "warn";
        builder.gc = {
          enabled = true;
          defaultKeepStorage = "20GB";
        };
      };
    };
  };

  systemd.user.services.docker = {
    # start rootless docker service only under rootless-docker user
    unitConfig.ConditionUser = lib.mkForce "rootless-docker";
    # set rwx group permission for runtime directory
    postStart = ''
      chown rootless-docker:rootless-docker ${runtimeDir}
      chmod 0770 ${runtimeDir}
    '';
  };

  # prune rootless docker
  systemd.user.services.docker-prune = {
    description = "Prune docker resources";

    restartIfChanged = false;
    unitConfig = {
      X-StopOnRemoval = false;
      ConditionUser = "rootless-docker";
    };

    serviceConfig.Type = "oneshot";

    environment = { inherit DOCKER_HOST; };

    script = ''
     # 1008h is 6 weeks
     ${config.virtualisation.docker.rootless.package}/bin/docker system prune -f --filter until=1008h
    '';

    startAt = "daily";
    after = [ "docker.service" ];
    requires = [ "docker.service" ];
  };

  users = {
    users.rootless-docker = {
      isNormalUser = true;
      group = "rootless-docker";
      uid = 1155;
      linger = true;
    };
    groups = {
      rootless-docker.gid = 1155;
    };
  };

  environment.variables = { inherit DOCKER_HOST; };

  security.sudo.extraConfig = ''
    Defaults:root,%wheel env_keep+=DOCKER_HOST
  '';
}
