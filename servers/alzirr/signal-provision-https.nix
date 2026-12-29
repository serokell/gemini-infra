{ ... }:
let
  hostname = "signal-provision.serokell.team";

  privateLogs = ''
    access_log off;
    error_log /dev/null;
  '';

  apiLocation = method: allow: {
    proxyPass = "http://127.0.0.1:8085";
    recommendedProxySettings = false;
    extraConfig = ''
      if ($request_method !~ "^(${method})$") {
        add_header Allow "${allow}" always;
        add_header Cache-Control "no-store" always;
        return 405;
      }
    '';
  };
in
{
  services.nginx = {
    appendHttpConfig = ''
      limit_req_zone $binary_remote_addr zone=signal_provision_rate:1m rate=30r/m;
      limit_conn_zone $binary_remote_addr zone=signal_provision_client:1m;
      limit_conn_zone $server_name zone=signal_provision_total:1m;
    '';

    virtualHosts = {
      # forceSSL generates a redirect server without the vhost's logging policy.
      "${hostname}-redirect" = {
        serverName = hostname;
        useACMEHost = hostname;
        extraConfig = privateLogs;
        locations."/".extraConfig = ''
          if ($request_uri != $uri) { return 404; }
          return 308 https://${hostname}$request_uri;
        '';
      };

      "${hostname}" = {
        onlySSL = true;
        enableACME = true;

        extraConfig = privateLogs + ''
          # Match and forward only canonical paths, without query strings.
          if ($request_uri != $uri) { return 404; }
          if ($uri ~ "^/[.]well-known/acme-challenge/") { return 404; }

          client_max_body_size 4k;
          client_header_timeout 15s;
          client_body_timeout 15s;
          client_body_buffer_size 4k;

          limit_req zone=signal_provision_rate burst=10 nodelay;
          limit_req_status 429;
          limit_conn signal_provision_client 10;
          limit_conn signal_provision_total 24;
          limit_conn_status 429;

          proxy_set_header Host $proxy_host;
          proxy_set_header Authorization $http_authorization;
          proxy_request_buffering on;
          proxy_connect_timeout 5s;
          proxy_send_timeout 15s;
          proxy_read_timeout 240s;
          proxy_next_upstream off;
          proxy_cache off;
          proxy_intercept_errors off;
          proxy_hide_header Cache-Control;
          add_header Cache-Control "no-store" always;
        '';

        locations = {
          "= /health" = apiLocation "GET" "GET";
          "= /v1/devices" = apiLocation "GET|POST" "GET, POST";
          "~ \"^/v1/devices/[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$\"" =
            apiLocation "DELETE" "DELETE";
          "/".return = "404";
        };
      };
    };
  };
}
