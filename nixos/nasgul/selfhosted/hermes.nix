{ config, inputs, pkgs, ... }:

let
  inherit (config.age) secrets;
  hermesUid = 950;
  # podman.socket is enabled for all users by virtualisation.podman; the
  # gateway unit (NoNewPrivileges, ProtectSystem=strict) cannot run podman
  # itself, so it talks to the API socket in the lingering hermes user manager.
  podmanSocket = "unix:///run/user/${toString hermesUid}/podman/podman.sock";
  inherit (config.homelab) domain;
  webappPort = 9119;
  webappUrl = "https://hermes.${domain}";
  matrixServer = config.services.matrix-tuwunel.settings.global.server_name;
in
{
  imports = [ inputs.hermes-agent.nixosModules.default ];

  age.secrets = {
    hermes_env.file = ../../../secrets/hermes_env.age;
    hermes_matrix_env.file = ../../../secrets/hermes_matrix_env.age;
  };

  users.users = {
    hermes = {
      uid = hermesUid;
      # Rootless podman needs subordinate ids; only normal users get them by default.
      autoSubUidGidRange = true;
    };
    "${config.mySystem.user}".extraGroups = [ "hermes" ];
  };

  homelab = {
    traefik.services.hermes.port = webappPort;

    # Podman image storage under /var/lib/hermes/.local is reproducible and excluded.
    backups.services.hermes.paths = [
      "/var/lib/hermes/.hermes"
      "/var/lib/hermes/workspace"
    ];

    auth.oidc = {
      # The dashboard can read and edit API keys: admins only.
      authorization_policies.hermes = {
        default_policy = "deny";
        rules = [{
          policy = "one_factor";
          subject = "group:admin";
        }];
      };
      clients = [{
        client_id = "hermes-dashboard";
        client_name = "Hermes";
        public = true;
        token_endpoint_auth_method = "none";
        require_pkce = true;
        pkce_challenge_method = "S256";
        authorization_policy = "hermes";
        redirect_uris = [ "${webappUrl}/auth/callback" ];
        scopes = [ "openid" "profile" "email" ];
      }];
    };
  };

  # The module writes config.yaml during activation, and the unit itself does
  # not change with the settings, so a settings-only change would never
  # restart the gateway (which reads e.g. the webapp block only at start).
  systemd.services.hermes-agent.restartTriggers = [
    (builtins.toJSON { inherit (config.services.hermes-agent) settings mcpServers; })
  ];

  services.hermes-agent = {
    enable = true;
    # Upstream's package defaults to version "0.0.0" (it expects the caller to
    # pass the release), and plugins with `requires_hermes` refuse to install
    # against it. Keep in sync with the hermes-agent tag in flake.nix.
    package = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
      version = "0.23.6";
    };
    addToSystemPackages = true;
    environmentFiles = [
      secrets.hermes_env.path
      # MATRIX_ACCESS_TOKEN of the bot; one token = one device, which keeps
      # the E2EE identity stable across restarts.
      secrets.hermes_matrix_env.path
    ];
    extraPackages = [ pkgs.podman ];
    environment = {
      # CONTAINER_HOST makes podman default to --remote.
      CONTAINER_HOST = podmanSocket;
      # Hermes prefers `docker` from PATH, and interactive shells on nasgul see
      # the rootful docker CLI; pin podman for both the gateway and the CLI.
      HERMES_DOCKER_BINARY = "${pkgs.podman}/bin/podman";
      MATRIX_HOMESERVER = "http://127.0.0.1:${toString (builtins.head config.services.matrix-tuwunel.settings.global.port)}";
      MATRIX_USER_ID = "@hermes:${matrixServer}";
      MATRIX_ALLOWED_USERS = "@${config.mySystem.user}:${matrixServer}";
      MATRIX_E2EE_MODE = "required";
      # Hermes bootstraps cross-signing once and writes the key here (0600).
      MATRIX_RECOVERY_KEY_OUTPUT_FILE = "/var/lib/hermes/.hermes/platforms/matrix/recovery-key.txt";
    };
    settings = {
      model = {
        # OPENROUTER_API_KEY comes from hermes_env.
        provider = "openrouter";
        default = "z-ai/glm-5.3-flash";
      };
      terminal = {
        backend = "docker";
        # A path inside the sandbox. The module default is the host
        # workingDirectory, which does not exist in the container; binding it
        # instead would let the agent plant context files (AGENTS.md) in the
        # host processes' cwd. /workspace persists under .hermes/sandboxes.
        cwd = "/workspace";
        docker_persist_across_processes = true;
        container_cpu = 4;
        container_memory = 8192;
      };
      # The gateway serves the Webapp (the browser version of Hermes Desktop);
      # the standalone `hermes dashboard` backend is deprecated.
      webapp = {
        enabled = true;
        host = "127.0.0.1";
        port = webappPort;
        # Required so the Webapp accepts the proxied Host header; it also
        # engages the auth gate on the loopback bind and fixes the callback.
        public_url = webappUrl;
      };
      # Sign-in providers and proxy trust are still read from this block.
      dashboard = {
        trusted_proxies = [ "127.0.0.1" ];
        oauth.self_hosted = {
          issuer = "https://auth.${domain}";
          client_id = "hermes-dashboard";
        };
      };
    };
    mcpServers = {
      onerep = {
        url = "https://onerep.local.longerhv.xyz/mcp";
        headers.Authorization = "Bearer \${MCP_ONEREP_API_KEY}";
      };
      # In-process server of the ha_mcp_tools HA integration, bound to loopback;
      # the secret direct-access path is the credential.
      home-assistant.url = "http://127.0.0.1:9584/\${MCP_HASS_SECRET_PATH}";
      # n8n's instance-level MCP server; the token is generated under Settings → MCP Access.
      n8n = {
        url = "http://127.0.0.1:${config.services.n8n.environment.N8N_PORT}/mcp-server/http";
        headers.Authorization = "Bearer \${MCP_N8N_ACCESS_TOKEN}";
      };
    };
  };
}
