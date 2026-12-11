{ pkgs, lib, ... }:
let
  cluster-name = "gemini";
  inherit (pkgs.lib) mkGress;
in {
  terranix-simple = {
    terraform = {
      enable = true;
      inherit cluster-name;
    };

    state = {
      enable = true;
      inherit cluster-name;
    };

    provider = {
      aws.enable = true;
      hcloud = {
        enable = true;
        hcloud-token = "kv/sys/hetzner/tokens/gemini";
      };
    };

    ami.enable = true;

    aws-route53-zones = {
      enable = true;
      inherit cluster-name;
    };

    vpc = {
      enable = true;
      inherit cluster-name;
      tags = {
        Terraform = "true";
        Environment = "production";
      };
    };
  };

  module.vpc = {
    public_subnet_enable_dns64 = false;
    public_subnet_enable_resource_name_dns_aaaa_record_on_launch = false;
  };

  resource.aws_key_pair.balsoft = {
    key_name = "balsoft";
    public_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDd2OdcSHUsgezuV+cpFqk9+Svtup6PxIolv1zokVZdqvS8qxLsA/rwYmQgTnuq4/zK/GIxcUCH4OxYlW6Or4M4G7qrDKcLAUrRPWkectqEooWRflZXkfHduMJhzeOAsBdMfYZQ9024GwKr/4yriw2BGa8GbbAnQxiSeTipzvXHoXuRME+/2GsMFAfHFvxzXRG7dNOiLtLaXEjUPUTcw/fffKy55kHtWxMkEvvcdyR53/24fmO3kLVpEuoI+Mp1XFtX3DvRM9ulgfwZUn8/CLhwSLwWX4Xf9iuzVi5vJOJtMOktQj/MwGk4tY/NPe+sIk+nAUKSdVf0y9k9JrJT98S/ cardno:000610645773";
  };

  # Allow ALL egress traffic
  resource.aws_security_group =
    let vpc_id = "\${module.vpc.vpc_id}";
    in lib.mapAttrs (name: lib.recursiveUpdate { inherit vpc_id name; }) {
      egress_all = {
        description = "Allow inbound and outbound egress traffic";
        egress = [(mkGress {
          port = 0;
          protocol = "-1";
        })];
      };
      # Allow SSH traffic
      ssh = {
        description = "Allow inbound and outbound traffic for ssh";

        ingress = map mkGress [
          {
            port = 22;
            protocol = "tcp";
          }

          {
            port = 17788;
            protocol = "tcp";
          }
        ];
      };
      # Allow HTTP(S) traffic
      http = {
        description = "Allow inbound and outbound http(s) traffic";

        ingress = map mkGress [
          {
            port = 80;
            protocol = "tcp";
          }

          {
            port = 443;
            protocol = "tcp";
          }
        ];
      };

      # Allow wireguard traffic
      wireguard =  {
        description = "Allow inbound and outbound traffic for wireguard";

        ingress = [(mkGress {
          port = 51820;
          protocol = "udp";
        })];
      };
    };
  output.gemini_ns.value = [ "\${aws_route53_zone.gemini_serokell_team.name_servers}" ];

}
