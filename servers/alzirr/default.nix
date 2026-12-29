{ modulesPath, inputs, config, lib, ... }:
{
  imports = [
    ./platform.nix    # hetzner-specific configuration
    ./deployment.nix  # deployment payload
    ./gitlab.nix
    ./signal-provision.nix
    ./signal-provision-https.nix
    ../../common/rootless-docker.nix
  ];

  # run nix-gc to keep at least 300GB free
  nix.gc.keep-gb = 300;

  networking.hostName = "alzirr";
  wireguard-ip-address = "172.21.0.25";
}
