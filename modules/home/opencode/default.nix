{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.mine.home.opencode;
  rules = import ./permissions.nix { inherit lib; };
  tools = import ./tools.nix;
  jsonFormat = pkgs.formats.json { };

  # Web search through the AI browser, behind the `websearch` tool.
  ai-search = pkgs.callPackage ./ai-search.nix { };

  # OpenCode loads a plugin directory's `index.ts` on the server and `tui.ts` in the client.
  hostPlugin = ./plugins/host;

  # Fallback chains without the unset reasons, as the crew plugins read them.
  crewFallback = lib.mapAttrs (
    _: lib.mapAttrs (_: lib.filterAttrs (_: target: target != null))
  ) cfg.crewFallback;
  crewOptions = {
    extras = cfg.crewExtras;
    presets = cfg.crewPresets;
    fallback = crewFallback;
    fallbackMinutes = cfg.crewFallbackMinutes;
    homeChecks = cfg.crewHomeChecks;
    homeCheckMinutes = cfg.crewHomeCheckMinutes;
    networkFailures = cfg.crewFallbackNetworkFailures;
    forbidden = cfg.crewFallbackForbiddenAs;
    scopeWatch = cfg.crewScopeCheck;
    scopeAskMinutes = cfg.crewScopeAskMinutes;
    idleCompactMinutes = cfg.crewIdleCompactionMinutes;
  }
  // lib.optionalAttrs (cfg.crewFallbackDefault != null) {
    fallbackDefault = cfg.crewFallbackDefault;
  }
  // lib.optionalAttrs (cfg.crewIdleCompaction != null) {
    idleCompact = cfg.crewIdleCompaction;
  };
  crewPlugin = ./plugins/crew;

  ruleType = lib.types.submodule {
    options = {
      action = lib.mkOption {
        type = lib.types.str;
        description = "Permission action: a tool name or `<server>_<tool>`; wildcards allowed.";
      };
      resource = lib.mkOption {
        type = lib.types.str;
        default = "*";
        description = "Matched resource: a path, command, agent ID, or other tool-specific value.";
      };
      effect = lib.mkOption {
        type = lib.types.enum [
          "allow"
          "ask"
          "deny"
        ];
        description = "Effect applied when this is the last matching rule.";
      };
    };
  };

  agentType = lib.types.submodule {
    freeformType = jsonFormat.type;
    options = {
      system = lib.mkOption {
        type = lib.types.nullOr lib.types.lines;
        default = null;
        description = "System prompt. Definitions are concatenated, so hosts can append sections.";
      };
      tools = lib.mkOption {
        type = lib.types.nullOr (lib.types.listOf lib.types.str);
        default = null;
        description = ''
          Allow-list of permission actions (see tools.nix). When set, the agent
          starts from a deny-all and only these actions are allowed again, with
          the shared safety rules re-applied. A `!` prefix denies.
        '';
      };
      subagents = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Subagents this agent may launch.";
      };
      permissions = lib.mkOption {
        type = lib.types.listOf ruleType;
        default = [ ];
        description = "Extra ordered permission rules, applied after `tools` and `subagents`.";
      };
    };
  };

  renderRule = rule: { inherit (rule) action resource effect; };

  # An agent gets the playbooks of the subagents it may launch.
  playbookRules =
    agent:
    map (rules.rule "deny" "skill") [
      "crew"
      "crew-*"
    ]
    ++ lib.optionals (agent.subagents != [ ]) (
      map (rules.rule "allow" "skill") ([ "crew" ] ++ map (id: "crew-${id}") agent.subagents)
    );

  # Turns the module's agent shape into a native V2 `agents` entry.
  renderAgent =
    name: agent:
    let
      helpers = [
        "_module"
        "system"
        "tools"
        "subagents"
        "permissions"
      ];
      permissions =
        lib.optionals (agent.tools != null) (rules.allowOnly agent.tools)
        ++ map (rules.rule "allow" "subagent") agent.subagents
        ++ lib.optionals (!(agent.disabled or false)) (playbookRules agent)
        ++ map renderRule agent.permissions;
    in
    lib.filterAttrs (key: value: value != null && !lib.elem key helpers) agent
    // lib.optionalAttrs (agent.system != null) {
      system = "{file:${pkgs.writeText "opencode-${name}.md" agent.system}}";
    }
    // lib.optionalAttrs (permissions != [ ]) { inherit permissions; };

  opusModel = "github-copilot/claude-opus-5.5";
  sonnetModel = "github-copilot/claude-sonnet-5.5";

  # The AI sandbox only provides the browser-use MCP server when it is enabled there.
  browserUse = cfg.mcpServers ? mcp_browseruse;

  # Subagents doing dev's work get its tools, minus questions and the scope.
  subagentTools = lib.subtractLists [
    "question"
    "scope_set"
  ] cfg.agents.dev.tools;

  devWorker = description: model: {
    inherit description;
    mode = "subagent";
    model = lib.mkDefault model;
    system = builtins.readFile ./prompts/dev-worker.md;
    tools = lib.mkDefault subagentTools;
  };

  # Read-only members: no edit tool, GitHub read actions only.
  inspectTools = lib.concatLists [
    tools.read
    [
      "shell"
      "skill"
    ]
    tools.research
    tools.context7
    tools.githubRead
  ];

  # Members with a `crew-<id>` playbook skill in ./skills/crew.
  playbooks = [
    "explore"
    "general"
    "dev-junior"
    "dev-senior"
    "dev-master"
    "reviewer"
    "critic"
    "pr"
    "vision"
  ];

  # Real files: with symlinks OpenCode would watch /nix/store.
  skillsDir = pkgs.runCommand "opencode-skills" { } ''
    mkdir -p "$out"
    ${lib.concatStrings (
      lib.mapAttrsToList (name: path: ''
        install -Dm644 ${path} "$out/${name}/SKILL.md"
      '') cfg.extraSkills
    )}
  '';
in
{
  options.mine.home.opencode = {
    enable = lib.mkEnableOption "opencode (AI)";
    defaultModel = lib.mkOption {
      type = lib.types.str;
      default = opusModel;
      description = "Default model as `provider/model`. The root default cannot carry a variant.";
    };
    defaultAgent = lib.mkOption {
      type = lib.types.str;
      default = "dev";
      description = "Default primary agent.";
    };
    agents = lib.mkOption {
      type = lib.types.attrsOf agentType;
      default = { };
      description = "Agents in the native V2 shape, plus the `tools` and `subagents` permission helpers.";
    };
    automationAgents = lib.mkOption {
      type = lib.types.attrsOf agentType;
      default = { };
      description = "Agents only available in the automation server.";
    };
    permissions = lib.mkOption {
      type = lib.types.listOf ruleType;
      default = [ ];
      description = "Extra global permission rules, appended after the built-in safety rules.";
    };
    providers = lib.mkOption {
      type = lib.types.attrsOf jsonFormat.type;
      default = { };
      description = ''
        Custom model providers as native V2 `providers` entries: a runtime
        `package`, `settings`, `headers`, `body`, and `models` with their
        `capabilities`, `limit`, `cost`, and `variants`. Packages ignore
        `settings` they do not know, so raw request fields belong in `body`.
      '';
    };
    mcpServers = lib.mkOption {
      type = lib.types.attrsOf jsonFormat.type;
      default = { };
      description = "MCP servers, as native V2 `mcp.servers` entries. The AI sandbox NixOS module adds its servers.";
    };
    plugins = lib.mkOption {
      type = lib.types.listOf jsonFormat.type;
      default = [ ];
      description = "Extra server plugins: package specs, plugin directories, or `{ package, options }`.";
    };
    tuiPlugins = lib.mkOption {
      type = lib.types.listOf jsonFormat.type;
      default = [ ];
      description = "Extra terminal (TUI) plugins in cli.json: package specs, plugin directories, or `{ package, options }`.";
    };
    skills = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Skills from the ai-skills pool exposed to opencode; definitions are
        concatenated. Every other pool skill is kept out of
        ~/.config/opencode/skills: OpenCode reads every installed skill
        eagerly, so the full pool exhausts memory.
      '';
    };
    extraSkills = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "Skills provided from Nix: skill ID to its SKILL.md, served from one store directory.";
    };
    searchProvider = lib.mkOption {
      type = lib.types.enum [
        "perplexity"
        "google"
      ];
      default = "perplexity";
      description = "ai-search backend used by the websearch tool.";
    };
    crewScopeCheck = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether a main session that stops with an agreed scope is checked by
        the `reviewer` member's model and told to continue when work within
        the scope remains (at most three times until the user speaks again).
      '';
    };
    crewScopeAskMinutes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = ''
        Minutes a scope form waits for the user. After that it closes, the
        scope stays unchanged, and the agent keeps working.
      '';
    };
    crewIdleCompaction = lib.mkOption {
      type = lib.types.nullOr (lib.types.ints.between 1 99);
      default = null;
      example = 45;
      description = ''
        Context fill, in percent, above which an idle main session is
        compacted after `crewIdleCompactionMinutes`, while its prompt cache is
        still warm. Null leaves it off until chosen in `/crew`, where each
        session can also change or turn it off.
      '';
    };
    crewIdleCompactionMinutes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = ''
        Idle minutes before idle compaction. Keep it below the prompt cache
        lifetime (five minutes unless the model sets `cache.ttl`), or below the
        `warming` duration when cache warming is on.
      '';
    };
    crewExtras = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            tools = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              example = [ "example_*" ];
              description = "Permission actions, wildcards allowed.";
            };
            description = lib.mkOption {
              type = lib.types.str;
              default = "";
            };
          };
        }
      );
      default = { };
      description = "Tools that stay off until a session turns them on in `/crew`, which remembers it for that session.";
    };
    crewPresets = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
      default = { };
      example = {
        max = {
          dev = "github-copilot/claude-opus-5.5#max";
          general = "github-copilot/claude-opus-5.5#max";
          vision = "github-copilot/gpt-6-luna#xhigh";
        };
      };
      description = "Named `/crew` presets: agent ID to `provider/model[#variant]`. An entry for the root session's agent also switches its model; presets are only applied when selected.";
    };
    crewFallback = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.attrsOf (
          lib.types.submodule {
            options = lib.genAttrs [ "quota" "auth" "network" ] (
              reason:
              lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Preset to fall back to on a `${reason}` refusal.";
              }
            );
          }
        )
      );
      default = { };
      example = {
        via-backup = {
          main = {
            quota = "backup";
            auth = "backup";
            network = "spare";
          };
          backup = {
            quota = "spare";
            auth = "spare";
            network = "spare";
          };
        };
        spare-only.main = {
          quota = "spare";
          auth = "spare";
          network = "spare";
        };
      };
      description = ''
        Named chains for automatic `/crew` fallback, selected per session in
        `/crew` (the Fallback entry is hidden while this is empty). A chain
        maps each preset to the preset the whole session tree switches to when
        its provider refuses a request because the quota is used up (`quota`),
        the credentials were rejected (`auth`: HTTP 401, and 403 unless
        `crewFallbackForbiddenAs` says otherwise), or the provider is
        unreachable (`network`: gateway errors and overloads, transport
        failures, timeouts and missing routes, once one request hit
        `crewFallbackNetworkFailures` of them in a row or OpenCode stopped
        retrying). Rate limits never fall back. A missing preset or reason
        means no fallback, and a preset is tried at most once per fallback.
      '';
    };
    crewFallbackMinutes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = ''
        Minutes after a `/crew` fallback before the crew returns to the preset
        it fell back from. When a provider of that preset has a
        `crewHomeChecks` command, the crew also waits until it passes.
      '';
    };
    crewHomeChecks = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        my-gateway = "/nix/store/...-gateway-ready/bin/gateway-ready";
      };
      description = ''
        Per provider ID, a command (run without arguments or a shell) that
        exits 0 once the provider takes requests again. A `/crew` fallback
        returns to a preset only when the checks of all its providers pass;
        providers without one return on `crewFallbackMinutes` alone.
      '';
    };
    crewHomeCheckMinutes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5;
      description = "Minutes between `crewHomeChecks` runs while a check keeps a fallback from returning.";
    };
    crewFallbackNetworkFailures = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = ''
        Network failures in a row of one request on one provider, counted
        over OpenCode's retries of that request, before `/crew` falls back for
        `network`. The count restarts with each new request, when the session
        changes provider, and after 10 minutes without a failure; when
        OpenCode stops retrying, the fallback happens at once.
      '';
    };
    crewFallbackForbiddenAs = lib.mkOption {
      type = lib.types.enum [
        "auth"
        "network"
      ];
      default = "auth";
      description = ''
        The `/crew` fallback reason for an HTTP 403 refusal; `network` falls
        back like an outage, at once.
      '';
    };
    crewFallbackDefault = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "via-backup";
      description = ''
        The `crewFallback` chain of every session that never picked one in
        `/crew`, existing sessions included; null means off. It acts once a
        preset is selected; Reset in `/crew` returns a session to it.
      '';
    };
    automationDisabled = lib.genAttrs [ "mcpServers" "plugins" ] (
      kind:
      lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "The ${kind} that automation sessions do without.";
      }
    );

    automationConfig = lib.mkOption {
      inherit (jsonFormat) type;
      readOnly = true;
      internal = true;
      description = "Config overlay for the automation server (OPENCODE_CONFIG_CONTENT).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.crewFallbackDefault == null || crewFallback ? ${cfg.crewFallbackDefault};
        message = "mine.home.opencode.crewFallbackDefault: there is no crewFallback chain `${toString cfg.crewFallbackDefault}`.";
      }
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (
        chain: presets:
        [
          {
            assertion = chain != "";
            message = "mine.home.opencode.crewFallback: chain names must not be empty.";
          }
        ]
        ++ lib.concatLists (
          lib.mapAttrsToList (
            preset: targets:
            [
              {
                assertion = cfg.crewPresets ? ${preset};
                message = "mine.home.opencode.crewFallback.${chain}.${preset}: there is no crew preset `${preset}`.";
              }
            ]
            ++ lib.mapAttrsToList (reason: target: {
              assertion = cfg.crewPresets ? ${target} && target != preset;
              message = "mine.home.opencode.crewFallback.${chain}.${preset}.${reason}: `${target}` is not another crew preset.";
            }) targets
          ) presets
        )
      ) crewFallback
    );

    mine.home.opencode = {
      agents = {
        # `dev` replaces the built-in build agent; plan is unused.
        build.disabled = true;
        plan.disabled = true;

        dev = {
          description = "Primary engineering agent: builds and debugs code, decompiles binaries, drives the browser, and researches.";
          mode = "primary";
          model = lib.mkDefault "${opusModel}#medium";
          system = builtins.readFile ./prompts/dev.md;
          tools = lib.concatLists [
            tools.read
            tools.write
            tools.research
            tools.opencode
            tools.github
            tools.context7
            tools.playwright
            (lib.optionals browserUse tools.browseruse)
            tools.ghidra
            [
              "question"
              "skill"
              "scope_set"
            ]
          ];
          subagents = [
            "general"
            "explore"
            "dev-junior"
            "dev-senior"
            "dev-master"
            "reviewer"
            "critic"
            "pr"
            "vision"
          ];
        };

        general = {
          description = "General-purpose assistant for software and configuration research, local code inspection, and web search.";
          model = lib.mkDefault "${opusModel}#medium";
          system = builtins.readFile ./prompts/general.md;
          tools = lib.mkDefault subagentTools;
        };

        # Its built-in rules come before the global ones, so these keep it read-only.
        explore = {
          model = lib.mkDefault "${sonnetModel}#xhigh";
          permissions =
            rules.shellExceptions
            ++ rules.envReads
            ++ [
              (rules.deny "edit")
              (rules.deny "webfetch")
            ];
        };

        dev-junior = devWorker "Implements repetitive, mechanical, or well-specified code changes whose design is decided: batches of edits, tests, renames, and known fixes." "${sonnetModel}#medium";
        dev-senior = devWorker "Implements complex code changes that need design judgment, deep debugging, or cross-cutting refactors." "${opusModel}#medium";
        dev-master = lib.mkMerge [
          (devWorker "Solves very tough problems that resisted other attempts: elusive or intermittent bugs, concurrency, performance, and deep design. Slow and expensive." "${opusModel}#max")
          { system = builtins.readFile ./prompts/dev-master.md; }
        ];

        reviewer = {
          description = "Reviews finished code changes without editing them and returns a verdict with findings by severity: bugs, security, missed requirements, and broken conventions.";
          mode = "subagent";
          model = lib.mkDefault "${opusModel}#high";
          system = builtins.readFile ./prompts/reviewer.md;
          tools = lib.mkDefault inspectTools;
        };

        critic = {
          description = "Critiques ideas, plans, and designs without implementing them: finds alternative options, trade-offs, risks, and wrong assumptions, and recommends one.";
          mode = "subagent";
          model = lib.mkDefault "${opusModel}#max";
          system = builtins.readFile ./prompts/critic.md;
          tools = lib.mkDefault inspectTools;
        };

        pr = {
          description = "Creates and manages GitHub pull requests using MCP GitHub tools.";
          mode = "subagent";
          model = lib.mkDefault "${opusModel}#medium";
          system = builtins.readFile ./prompts/pr.md;
          tools = tools.read ++ tools.write ++ tools.github;
        };

        vision = {
          description = "Analyzes images and returns a text description or answers questions about them.";
          mode = "subagent";
          model = lib.mkDefault "github-copilot/gpt-6-luna";
          system = ''
            You are a vision analysis agent. When given an image file path, read it and analyze its contents.
            Provide detailed, structured descriptions of what you see. Answer any specific questions about the image.
          '';
          tools = [
            "read"
            "glob"
          ];
        };

        refine = {
          description = "Writing Analyzing and Improving Prompt";
          mode = "primary";
          hidden = true;
          model = lib.mkDefault "github-copilot/gpt-6-luna";
          system = builtins.readFile ./prompts/english.md;
          tools = [ ];
        };

        notification-analyzer = {
          description = "Classifies desktop notifications and outputs structured action markers.";
          mode = "primary";
          hidden = true;
          model = lib.mkDefault "github-copilot/gpt-6-luna";
          system = builtins.readFile ./prompts/notification.md;
          tools = [ ];
        };
      };

      automationAgents.follow-prompt = {
        description = "Follows the user's prompt exactly.";
        mode = "primary";
        model = lib.mkDefault "${opusModel}#medium";
        system = builtins.readFile ./prompts/follow-prompt.md;
        tools = lib.concatLists [
          tools.read
          tools.write
          [ "websearch" ]
          tools.context7
          tools.github
        ];
      };

      extraSkills = {
        debugging = ./skills/debugging.md;
        ghidra = ./skills/ghidra.md;
        browser-automation =
          if browserUse then ./skills/browser-automation-browseruse.md else ./skills/browser-automation.md;
        # Playbooks: the default crew strategy and briefing each member.
        crew = ./skills/crew/strategy.md;
      }
      // lib.listToAttrs (
        map (id: lib.nameValuePair "crew-${id}" (./skills/crew + "/${id}.md")) playbooks
      );

      skills = [
        "cpp-pro"
        "python-pro"
        "hyprland"
        "nixos"
      ];

      automationConfig = {
        agents = lib.mapAttrs renderAgent cfg.automationAgents;
        # One-shot automation sessions need no Ghidra JVM.
        mcp.servers = lib.genAttrs (
          lib.optional (cfg.mcpServers ? mcp_ghidra) "mcp_ghidra" ++ cfg.automationDisabled.mcpServers
        ) (name: cfg.mcpServers.${name} // { disabled = true; });
        # One-shot automation sessions need no subagent controls.
        plugins = map (name: "-${name}") ([ "crew" ] ++ cfg.automationDisabled.plugins);
      };
    };

    # Only the chosen skills are deployed; the rest is pruned.
    mine.home.ai-skills.include = cfg.skills;

    xdg.desktopEntries.opencode = {
      name = "opencode (unsafe)";
      genericName = "OpenCode - AI coding agent";
      comment = "OpenCode with a private, unsandboxed server";
      exec = "tmux new-session -A -D -s ocode_u1 opencode --standalone";
      terminal = true;
      icon = "utilities-terminal";
      type = "Application";
      categories = [ "Utility" ];
    };

    home.packages = [ ai-search ];

    xdg.configFile = {
      "opencode/cli.json" = {
        # The TUI rewrites this file when settings change in its dialog; Nix stays authoritative.
        force = true;
        source = jsonFormat.generate "opencode-cli.json" {
          "$schema" = "https://opencode.ai/v2/cli.json";
          theme.name = "catppuccin";
          tabs.mode = "off";
          plugins = [
            {
              package = "${crewPlugin}";
              options = crewOptions;
            }
          ]
          ++ cfg.tuiPlugins;
        };
      };
    };

    programs.opencode = {
      enable = true;
      package = pkgs.opencode;
      settings = {
        model = cfg.defaultModel;
        default_agent = cfg.defaultAgent;
        share = "disabled";
        update = "disable";
        websearch.provider = "ai-search";
        skills = [ "${skillsDir}" ];
        permissions =
          rules.global
          ++ lib.concatMap (extra: map (tool: rules.rule "deny" tool "*") extra.tools) (
            lib.attrValues cfg.crewExtras
          )
          ++ map renderRule cfg.permissions;
        agents = lib.mapAttrs renderAgent cfg.agents;
        mcp.servers = cfg.mcpServers;
        commands.grill-me = {
          description = "Relentless design-tree interview to stress-test a plan before building.";
          template = ''
            {file:${./prompts/grill-me.md}}

            Subject (if empty, grill me on the current plan/conversation): $ARGUMENTS
          '';
        };
        plugins = [
          {
            package = "${hostPlugin}";
            options = {
              command = lib.getExe ai-search;
              provider = cfg.searchProvider;
            };
          }
          {
            package = "${crewPlugin}";
            options = crewOptions;
          }
        ]
        ++ cfg.plugins;
      }
      // lib.optionalAttrs (cfg.providers != { }) { inherit (cfg) providers; };
    };
  };
}
