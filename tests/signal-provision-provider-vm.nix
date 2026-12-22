# From the repository root:
# nix build --impure --no-link --expr 'let f = builtins.getFlake (toString ./.); in f.inputs.nixpkgs.legacyPackages.x86_64-linux.testers.runNixOSTest (import ./tests/signal-provision-provider-vm.nix { inherit f; })'
{ f }:
{
  name = "signal-provision-provider";
  node.specialArgs.inputs = f.inputs;
  nodes.machine = { config, lib, pkgs, ... }:
    let
      vaultConfig = f.nixosConfigurations.alzirr.config.vault-secrets;
      fakeVault = pkgs.writeShellScriptBin "vault" ''
        set -euo pipefail
        case "$*" in
          'write -format=json auth/approle/login -')
            ${pkgs.jq}/bin/jq -e '.role_id == "fixture-role" and .secret_id == "fixture-secret"' >/dev/null
            printf '%s\n' '{"auth":{"client_token":"fixture-vault-token"}}'
            ;;
          'read -format=json passwords/data/chatfusion/signal-provision')
            test "$VAULT_TOKEN" = fixture-vault-token
            cat /run/vault-fixture.json
            ;;
          *) exit 99 ;;
        esac
      '';
    in {
      imports = [
        f.inputs.vault-secrets.nixosModules.vault-secrets
        ../servers/alzirr/signal-provision.nix
      ];
      vault-secrets = {
        inherit (vaultConfig) vaultPrefix approlePrefix;
        vaultAddress = "http://127.0.0.1:1";
      };
      environment.systemPackages = [ pkgs.diffutils ];
      # Tests explicitly start units after installing their synthetic inputs.
      systemd.services.signal-provision-secrets = {
        path = lib.mkBefore [ fakeVault ];
        wantedBy = lib.mkForce [ ];
        serviceConfig.Restart = lib.mkForce "no";
      };
      systemd.services.signal-android.wantedBy = lib.mkForce [ ];
      systemd.paths.signal-provision-token.wantedBy = lib.mkForce [ ];

      # Use the actual API credential declaration with a verifier that reads
      # the credential inside the service, without needing a guest or AVD.
      systemd.services.credential-probe = {
        after = [ "vault-signal-provision-secrets.service" ];
        path = [ pkgs.diffutils ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          inherit (config.systemd.services.signal-provision.serviceConfig) LoadCredential;
          User = "signal-provision";
        };
        script = ''
          cmp -- "$CREDENTIALS_DIRECTORY/signal-provision-token" /run/expected-bearer
        '';
      };
    };

  testScript = ''
    import json
    import tempfile
    from pathlib import Path

    credentials = "/root/vault-secrets.env.d/gemini-alzirr-signal-provision"
    destination = "/run/secrets/signal-provision-api/token"
    provider = "vault-signal-provision-secrets.service"

    def write(path, text):
        with tempfile.TemporaryDirectory() as work:
            fixture = Path(work) / "fixture"
            fixture.write_text(text)
            machine.copy_from_host(str(fixture), path)

    def secret(fields):
        write("/run/vault-fixture.json", json.dumps({"data": {"data": fields}}))

    machine.wait_for_unit("multi-user.target")
    machine.succeed("install -d -m0700 /root/vault-secrets.env.d")
    write(credentials, "VAULT_ROLE_ID=fixture-role\nVAULT_SECRET_ID=fixture-secret\n")
    machine.succeed(f"chmod 0600 {credentials}")
    secret({"token": None})
    machine.fail(f"systemctl start {provider}")
    machine.fail(f"test -e {destination}")
    machine.fail("systemctl start credential-probe")
    machine.fail("systemctl is-active --quiet signal-provision.service")

    bearer = "a1" * 32
    secret({"token": bearer})
    machine.succeed(f"systemctl start {provider}")
    machine.succeed(f"test \"$(systemctl show -p Id --value {provider})\" = signal-provision-secrets.service")
    machine.succeed(f"test \"$(stat -c '%u:%g:%a:%s' {destination})\" = 0:0:400:65")
    write("/run/expected-bearer", bearer + "\n")
    machine.succeed("systemctl start credential-probe")
    machine.succeed("systemctl start signal-provision-token.path")
    machine.wait_for_unit("signal-provision-token.target")
    machine.fail("systemctl is-active --quiet signal-provision.service")
    machine.fail("systemctl is-active --quiet signal-android.service")

    before = machine.succeed(f"stat -c '%i %a' {destination}")
    secret({"token": "b2" * 32, "extra/field": "fixture"})
    machine.fail(f"systemctl restart {provider}")
    assert machine.succeed(f"stat -c '%i %a' {destination}") == before
    machine.succeed(f"cmp {destination} /run/expected-bearer")
    machine.succeed("systemctl is-active --quiet credential-probe")

    second = "b2" * 32
    secret({"token": second})
    machine.succeed(f"systemctl restart {provider}")
    assert machine.succeed(f"stat -c '%i %a' {destination}") != before
    write("/run/expected-bearer", second + "\n")
    machine.succeed("systemctl restart credential-probe")
    machine.fail("systemctl is-active --quiet signal-android.service")
    journal = machine.succeed("journalctl -u signal-provision-secrets.service --no-pager")
    assert all(value not in journal for value in (bearer, second, "fixture-secret", "fixture-vault-token"))
  '';
}
