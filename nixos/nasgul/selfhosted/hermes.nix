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

  # Plugins live in subdirectories of one repo, each reviewed at its own commit.
  # Keep revs in sync with plugin-catalog/<name>.yaml of the hermes-agent tag.
  officialPlugin = { name, rev, hash }:
    let
      src = pkgs.fetchFromGitHub {
        owner = "NousResearch";
        repo = "hermes-official-plugins";
        inherit rev hash;
      };
    in
    pkgs.runCommandLocal name { } "cp -r ${src}/${name} $out";
  # The "Model routes" delegation backend (model_map).
  advancedDelegation = officialPlugin {
    name = "advanced-delegation";
    rev = "610da681bc9d1ce86b7ce600ace33d3e614d09c9";
    hash = "sha256-Jdq7RHXyyBrXOdItVBLtXYbY/okv5hKpddZA2h1Yf8k=";
  };
  # Model provider on a Claude subscription, through the claude CLI from
  # extraPackages. Needs a one-time `claude auth login` as the hermes user.
  # Model providers load without a plugins.enabled entry.
  claudeSubscription = officialPlugin {
    name = "claude-subscription-directsdk";
    rev = "6620f7ca295d86cc622e9dc4d5817fd5a695297f";
    hash = "sha256-YxZ5+TSOeLy4JCdPPpwNwBQBLB2+WevKd8fXcjsXc7E=";
  };
  # Skills plus a hook that injects the using-superpowers bootstrap into the
  # first turn of each session. The repo keeps its manifest in .hermes-plugin/;
  # extraPlugins needs it at the root, a layout the plugin also supports.
  superpowers =
    let
      src = pkgs.fetchFromGitHub {
        owner = "obra";
        repo = "superpowers";
        rev = "522986dabe61efd8bee711a6ffe30df679cf6195"; # v7.1.0
        hash = "sha256-uAzQlxQtuWLyT1XQqm/NOSzkT5TXpQgWLH+tUWMiXSM=";
      };
    in
    pkgs.runCommandLocal "superpowers" { } ''
      mkdir $out
      cp ${src}/.hermes-plugin/{plugin.yaml,__init__.py} ${src}/LICENSE $out
      cp -r ${src}/skills $out
    '';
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

  # Rootless podman (pasta) opens the sandbox's connections as host sockets of
  # the hermes user, so every service on a host address (LAN, nebula, docker
  # bridges) is reachable from the sandbox. Allow only DNS and Traefik there.
  # Loopback stays open: the gateway itself uses tuwunel and the HA MCP server
  # on 127.0.0.1, and pasta does not map the sandbox to host loopback.
  networking.nftables.tables.hermes-sandbox = {
    family = "inet";
    content = ''
      chain output {
        # Ahead of Docker's nat output chain (dstnat, -100), which rewrites
        # connections to published ports (e.g. 0.0.0.0:9999) to container IPs
        # that are no longer local.
        type filter hook output priority -200; policy accept;
        meta skuid ${toString hermesUid} jump sandbox
      }
      chain sandbox {
        fib daddr type local jump host_addr
        # Docker bridge networks: containers are reachable by IP from the host.
        ip daddr 172.16.0.0/12 meta l4proto tcp reject with tcp reset
        ip daddr 172.16.0.0/12 reject
      }
      chain host_addr {
        ip daddr 127.0.0.0/8 accept
        ip6 daddr ::1 accept
        meta l4proto { tcp, udp } th dport 53 accept
        tcp dport { 80, 443 } accept
        meta l4proto tcp reject with tcp reset
        reject
      }
    '';
  };

  # The module writes config.yaml during activation, and the unit itself does
  # not change with the settings, so a settings-only change would never
  # restart the gateway (which reads e.g. the webapp block only at start).
  systemd.services.hermes-agent.restartTriggers = [
    (builtins.toJSON { inherit (config.services.hermes-agent) settings mcpServers extraPlugins; })
  ];

  # extraPlugins symlinks into the store, but Hermes stages provider plugins by
  # copying them with their modes and renaming the copy, which fails on a
  # read-only directory. Install a writable copy instead, until a release has
  # the fix: https://github.com/NousResearch/hermes-agent/pull/160409
  systemd.services.hermes-agent.preStart = ''
    plugin=/var/lib/hermes/.hermes/plugins/claude-subscription-directsdk
    rm -rf "$plugin"
    mkdir -p "$(dirname "$plugin")"
    cp -r --no-preserve=mode ${claudeSubscription} "$plugin"
  '';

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
    # The module puts these on the gateway PATH and in the hermes user's
    # profile. Note that terminal commands run in the podman sandbox, which
    # does not see host packages.
    extraPackages = with pkgs; [ podman gh unstable.claude-code ];
    extraPlugins = [ advancedDelegation superpowers ];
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
      # Replaces the whole list in config.yaml on every activation, so plugins
      # enabled from the UI must be added here too.
      plugins.enabled = [ "advanced-delegation" "superpowers" ];
      # "Model routes": the agent picks one of these for each subagent, seeing
      # only names and descriptions. Ordered cheapest first, which the plugin's
      # model-routing skill relies on.
      delegation = {
        backend = "model_map";
        backends.model_map = {
          default = "fast";
          options = [
            {
              name = "fast";
              description = "Cheap and quick";
              provider = "openrouter";
              model = "z-ai/glm-5.3-flash";
            }
            {
              name = "balanced";
              description = "Mid-priced";
              provider = "claude-subscription-directsdk-experimental";
              model = "claude-sonnet-5-5";
            }
            {
              name = "deep";
              description = "Slow and careful";
              # On the Claude subscription: uses plan limits, not OpenRouter credit.
              provider = "claude-subscription-directsdk-experimental";
              # Newest Opus that the pinned plugin and claude-code 2.1.332 know.
              model = "claude-opus-5-5";
              reasoning_effort = "high";
            }
          ];
        };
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
        docker_forward_env = [ "GITHUB_TOKEN" "GITHUB_TOKEN_LOOM" ];
        # Hermes does not mount plugin skills into the sandbox. Use the same path
        # there, so the skill paths given to the agent resolve to the companion
        # files and scripts.
        docker_volumes = [ "${superpowers}:${superpowers}:ro" ];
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
    };
  };
}
