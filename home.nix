{
  lib,
  osConfig,
  pkgs,
  inputs,
  ...
}:

let
  llm = osConfig.local.llm;
  opencodeModel = if llm.opencode.model != null then llm.opencode.model else llm.model;
  opencodeModels = lib.unique (
    [
      llm.model
      opencodeModel
    ]
    ++ llm.extraModels
  );
  opencodeRemotes = lib.mapAttrs (host: remote: {
    npm = "@ai-sdk/openai-compatible";
    name = host;
    options.baseURL = remote.baseURL;
    models = lib.genAttrs remote.models (m: {
      name = "${m} (${host})";
      limit = {
        context = remote.contextLength;
        output = 16384;
      };
    });
  }) llm.opencode.remotes;

  # Speech recognition on the GPU through Vulkan, as llama-swap.nix does; this
  # build comes from the binary cache. Models: /scratch/models/whisper on hn7306.
  whisperVulkan = pkgs.whisper-cpp.override {
    vulkanSupport = true;
  };

  # Subtitle translation through the host's LLM server (scripts/). Its
  # defaults are this host's local.llm server and model.
  srtTranslate = pkgs.writers.writePython3Bin "srt-translate" { flakeIgnore = [ "E501" ]; } (
    builtins.replaceStrings
      [ "@BASE_URL@" "@MODEL@" ]
      [
        llm.baseURL
        (if llm.model != null then llm.model else "")
      ]
      (builtins.readFile ./scripts/srt-translate.py)
  );
in
{
  imports = [ inputs.hex.homeManagerModules.hex ];

  home.username = "scott";
  home.homeDirectory = "/home/scott";

  # Tip: in helix, select the list and pipe it through `sort` to alphabetize
  home.packages = with pkgs; [
    alacritty
    # Links rocm-smi for btop's AMD GPU panel; rocmSupport is not on globally.
    (btop.override { rocmSupport = true; })
    brave
    claude-code
    cowsay
    deadnix
    direnv
    evince
    ffmpeg # audio for whisper-cli: -vn -ac 1 -ar 16000
    fish
    gh
    git-credential-manager
    gnomeExtensions.tiling-shell # GNOME only
    grc
    htop
    hunspell
    hunspellDicts.nb-no
    jq
    languagetool
    lazygit
    poppler-utils # PDF to text conversion
    rnote
    tesseract

    libreoffice-stable
    microsoft-edge
    nix-output-monitor
    obsidian
    proton-pass
    protonmail-desktop # Proton Mail + Calendar
    python3Packages.huggingface-hub # hf download: GGUFs for llama-swap
    signal-desktop
    srtTranslate # let binding above
    tilix
    tmux
    trayscale # Tailscale tray app; needs --operator=scott (configuration.nix)
    uv
    vscode
    whisperVulkan # let binding above; whisper-cli
    wl-clipboard # helix system clipboard (space + y yanks to it)
  ];

  programs.obs-studio = {
    enable = true;
    plugins = with pkgs.obs-studio-plugins; [
      wlrobs
      obs-backgroundremoval
      obs-pipewire-audio-capture
    ];
  };
  programs.helix = {
    enable = true;
    defaultEditor = true;
    settings = {
      #theme = "autumn_night_transparent";
      theme = "ao";
      editor.cursor-shape = {
        normal = "block";
        insert = "bar";
        select = "underline";
      };
    };
    languages.language = [
      {
        name = "nix";
        auto-format = true;
        formatter.command = "${pkgs.nixfmt}/bin/nixfmt";
      }
    ];
    themes = {
      autumn_night_transparent = {
        "inherits" = "autumn_night";
        "ui.background" = { };
      };
    };
  };

  programs.fish = {
    enable = true;
    interactiveShellInit = ''
      set fish_greeting # Disable greeting
    '';
    plugins = [
      # Enable a plugin (here grc for colorized command output) from nixpkgs
      {
        name = "grc";
        src = pkgs.fishPlugins.grc.src;
      }
      # Plugin packaged by hand from GitHub
      {
        name = "z";
        src = pkgs.fetchFromGitHub {
          owner = "jethrokuan";
          repo = "z";
          rev = "e0e1b9dfdba362f8ab1ae8c1afc7ccf62b89f7eb";
          sha256 = "0dbnir6jbwjpjalz14snzd3cgdysgcs3raznsijd6savad3qhijc";
        };
      }
    ];
  };

  programs.firefox = {
    enable = true;
    profiles.default.settings = {
      "widget.gtk.libadwaita-colors.enabled" = false;
      "browser.theme.native-theme" = false;
    };
    configPath = ".mozilla/firefox";
  };
  programs.git = {
    enable = true;
    settings = {
      user = {
        name = "brokenpike";
        email = "brokenpike@garmr.org";
      };
      credential = {
        helper = "manager";
        # "cache" forgot logins after minutes; the GNOME keyring keeps one per
        # GitHub account (brokenpike and vegtamr-no).
        credentialStore = "secretservice";
      };
    };
    signing.format = "openpgp";
  };
  programs.kitty = {
    enable = true;
    settings = {
      shell = "${pkgs.fish}/bin/fish";
      # Splits first, so new windows split; stack shows one window full size
      # (ctrl+shift+l switches layout).
      enabled_layouts = "splits,stack";
    };
    # ctrl+shift+down replaces kitty's scroll-one-line-down, which
    # ctrl+shift+j still does. Move between splits with ctrl+shift+[ and ],
    # resize with ctrl+shift+r.
    keybindings = {
      "ctrl+shift+down" = "launch --location=hsplit --cwd=current"; # top / bottom
      "f6" = "launch --location=vsplit --cwd=current"; # side by side
      "f7" = "layout_action rotate";
    };
  };

  # Hex voice dictation: hold the shortcut, speak, it pastes. Transcribes on
  # this machine (Vulkan, CPU fallback). Its Linux beta targets wlroots
  # compositors; on GNOME it pastes through the RemoteDesktop portal and takes
  # its shortcut from the GlobalShortcuts portal, so GNOME asks once for each.
  # Like the GGUFs, the speech model is not downloaded automatically: run
  # `hex model install` once.
  programs.hex = {
    enable = true;
    autostart = true;
  };

  # OpenCode coding agent, using the local LLM server set in llm.nix. It runs
  # as scott with scott's permissions, unlike Hermes, so it asks before editing
  # files or running commands. Server, model and context come from llm.nix; a
  # host without a local model gets no OpenCode.
  programs.opencode = lib.mkIf (llm.model != null) {
    enable = true;
    settings = {
      "$schema" = "https://opencode.ai/config.json";

      # Hermes' model unless local.llm.opencode.model is set; see llm.nix for
      # when two models make sense. It also serves the small helper tasks.
      model = "local/${opencodeModel}";
      small_model = "local/${opencodeModel}";

      autoupdate = false; # the version comes from nixpkgs
      share = "disabled"; # never upload sessions to opencode.ai
      # Only the tailnet's own servers. OpenCode 2 otherwise also lists free
      # cloud models (provider "opencode"), which would send the code out.
      enabled_providers = [ "local" ] ++ lib.attrNames llm.opencode.remotes;

      # Other hosts' servers (local.llm.opencode.remotes), one provider each.
      provider = opencodeRemotes // {
        local = {
          npm = "@ai-sdk/openai-compatible";
          name = "Local";
          options.baseURL = llm.baseURL;
          # OpenCode only offers the models declared here. The context equals
          # what the server gives each slot, so it matches Hermes.
          models = lib.genAttrs opencodeModels (
            m:
            {
              name = "${m} (local)";
              limit = {
                context = llm.contextLength;
                output = 16384;
              };
            }
            # Set in llm.nix, and only on the default model: the extra models may
            # not accept reasoning levels.
            // lib.optionalAttrs (m == llm.model && llm.reasoningEffort != null) {
              options.reasoningEffort = llm.reasoningEffort;
            }
          );
        };
      };

      # Reading files is allowed by default (except .env). Rules are matched
      # top to bottom and the last match wins.
      permission = {
        edit = "ask";
        webfetch = "allow";
        websearch = "allow";
        bash = {
          "*" = "ask";
          "git diff" = "allow";
          "git diff *" = "allow";
          "git log" = "allow";
          "git log *" = "allow";
          "git status" = "allow";
          "git status *" = "allow";
          "git push *" = "deny";
          "rm *" = "deny";
          "sudo *" = "deny";
        };
      };
    };
  };
  # GNOME power: never suspend on mains power (the machines serve the tailnet,
  # see the Power section in configuration.nix), suspend after 15 minutes on
  # battery (GNOME's default). The screen goes off after 10 minutes either
  # way, which saves most of the idle power while keeping the machine
  # reachable.
  dconf.settings = {
    "org/gnome/settings-daemon/plugins/power" = {
      sleep-inactive-ac-type = "nothing";
      sleep-inactive-battery-type = "suspend";
      sleep-inactive-battery-timeout = 900;
    };
    "org/gnome/desktop/session".idle-delay = lib.hm.gvariant.mkUint32 600;

    # Switch Hex's speech model between English and Norwegian. On Wayland Hex
    # can't follow the keyboard layout, so the switch is a shortcut. This list
    # replaces any custom shortcuts made in GNOME Settings; add new ones here.
    "org/gnome/settings-daemon/plugins/media-keys".custom-keybindings = [
      "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/hex-english/"
      "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/hex-norwegian/"
    ];
    "org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/hex-english" = {
      name = "Hex: English";
      command = "hex model use parakeet_unified_en --language en";
      binding = "<Super><Alt>e";
    };
    "org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/hex-norwegian" = {
      name = "Hex: Norwegian";
      command = "hex model use nb_whisper_medium --language no";
      binding = "<Super><Alt>n";
    };
  };

  # Home Manager release this config was first written for. Do not bump this
  # when upgrading; see the Home Manager release notes before changing it.
  home.stateVersion = "24.05";

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;
}
