{ config, pkgs, lib, ... }@args:
let
  vs = config.vault-secrets.secrets;
  gitlab = import ../../common/gitlab.nix args;

  chatfusionProxyPort = 8929;
  cfAccessHeadersFile = "${vs.gitlab-runner}/cf-access-headers.conf";
in rec {
  vault-secrets.secrets.gitlab-runner = {
    services = [ "gitlab-runner" "nginx" ];
    extraScript = ''
      printf 'proxy_set_header CF-Access-Client-Id "%s";\nproxy_set_header CF-Access-Client-Secret "%s";\n' \
        "$(cat "$secretsPath/CF_ACCESS_CLIENT_ID")" \
        "$(cat "$secretsPath/CF_ACCESS_CLIENT_SECRET")" \
        > "$secretsPath/cf-access-headers.conf"

      # The nginx reload check needs access outside the startup credentials directory.
      ${pkgs.acl}/bin/setfacl -m u:${config.services.nginx.user}:--x "$secretsPath"
      ${pkgs.acl}/bin/setfacl -m u:${config.services.nginx.user}:r-- "$secretsPath/cf-access-headers.conf"
    '';
  };

  services.nginx = {
    enable = true;
    virtualHosts.chatfusion-gitlab-proxy = {
      listen = [ { addr = "127.0.0.1"; port = chatfusionProxyPort; } ];
      locations."/" = {
        proxyPass = "https://gitlab.jaan.online";
        recommendedProxySettings = false;
        extraConfig = ''
          proxy_ssl_server_name on;
          proxy_ssl_verify on;
          proxy_ssl_verify_depth 3;
          proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
          client_max_body_size 0;
          include ${cfAccessHeadersFile};
        '';
      };
    };
  };

  services.gitlab-runner = {
    enable = true;
    settings.concurrent = 10;
    services = {
      # https://gitlab.jaan.online/ssi/serokell/chatfusion
      chatfusion = gitlab.shellRunner {
        ciServerTokenFile = "${vs.gitlab-runner}/AUTH_TOKEN_CHATFUSION_SHELL";
        ciServerUrl = "http://127.0.0.1:${toString chatfusionProxyPort}";
      } {};
    };
  };

  systemd.services.gitlab-runner = {
    wants = [ "nginx.service" ];
    after = [ "nginx.service" ];
    serviceConfig = {
      SupplementaryGroups = [ "rootless-docker" ];
      Environment = [
        "GNUPGHOME=/var/lib/gitlab-runner/.gnupg"
      ];
      # The secret is root-only and the unit runs as a DynamicUser.
      LoadCredential = [ "private_gpg_key:${vs.gitlab-runner}/private_gpg_key" ];
    };
    preStart = ''
      install -d -m 700 /var/lib/gitlab-runner/.gnupg

      ${pkgs.coreutils}/bin/base64 -d "$CREDENTIALS_DIRECTORY/private_gpg_key" | \
        ${pkgs.gnupg}/bin/gpg --batch \
          --homedir /var/lib/gitlab-runner/.gnupg \
          --import
   '';
  };

  environment.systemPackages = [ pkgs.git pkgs.gnupg ];
}
