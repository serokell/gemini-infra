{ config, pkgs, lib, ... }:
let
  inherit (lib) recursiveUpdate optionalString;
in {
  shellRunner = { ciServerTokenFile, ciServerUrl ? "https://gitlab.com", cloneUrl ? ciServerUrl }: extraConfig: (recursiveUpdate {
    executor = "shell";
    # Since GitLab 17.0 runners tags are specified in Web UI
    # tagList = [ "shell-executor" "nix" ];
    # some of our pipelines don't set any tag
    # runUntagged = true;

    environmentVariables = {
      # set rootless docker socket, if rootless-docker user is present in server config
      DOCKER_HOST = optionalString (config.users.users ? rootless-docker)
        "unix:///run/user/${builtins.toString config.users.users.rootless-docker.uid}/docker.sock";
    };

    # registrationConfigFile from the /nix/store raises a warning, but in our particular case
    # this should be fine because it doesn't contain any plain-test secrets
    authenticationTokenConfigFile = pkgs.writeText "gitlab-registration.sh" ''
      CI_SERVER_URL="${ciServerUrl}"
      CLONE_URL="${cloneUrl}"
      CI_SERVER_TOKEN=$(cat ${lib.escapeShellArg ciServerTokenFile})
    '';

    # gitlab-runner may reuse an existing checkout, but it will fail to clean
    # it up if it contains non-writable directories (e.g. copied from the nix
    # store by the previous job). This script makes all directories writable.
    # Upstream issue: https://gitlab.com/gitlab-org/gitlab-runner/-/issues/164
    preGetSourcesScript = pkgs.writeShellScript "make-directories-writable.sh" ''
      if [ -d "$CI_PROJECT_DIR" ]; then
      # ignoring .git, find directories with 'w' bit unset and set the bit
      find "$CI_PROJECT_DIR" \
      -path "$CI_PROJECT_DIR/.git" -prune \
      -o "(" -type d -a -not -perm -u=w ")" -exec chmod --verbose u+w {} ";"
      fi
      '';
  } extraConfig);
}
