# llama.cpp behind llama-swap on gz302, the home LLM server: one
# OpenAI-compatible endpoint on port 8080 for Hermes, OpenCode and Open WebUI
# (local.llm.baseURL), shared on the tailnet with tailscale serve. The same
# Qwen pair as hosts/hn7306/llama-swap.nix, except that Qwen3.6 is the MTP
# build here (2026-11-27); see there and devnotes.md for the benchmarks
# behind the choices.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Vulkan beat ROCm on hn7306.
  vulkan = pkgs.llama-cpp.override {
    vulkanSupport = true;
  };

  # World-readable: the service runs as a DynamicUser.
  models = "/srv/models";

  # llama-server splits --ctx-size across its slots, so each slot gets
  # local.llm.contextLength, the size Hermes checks against its 64,000 minimum.
  # Two on Qwen3.6: Hermes and Open WebUI.
  slots = 2;

  server =
    backend: flags:
    lib.concatStringsSep " " (
      [
        (lib.getExe' backend "llama-server")
        "--port \${PORT}"
        "--n-gpu-layers 999"
        "--flash-attn on"
        "--jinja"
      ]
      ++ flags
    );
in
{
  systemd.tmpfiles.rules = [ "d ${models} 0755 scott users -" ];

  services.llama-swap = {
    enable = true;
    # Not "localhost", which can resolve to ::1; the clients use 127.0.0.1.
    listenAddress = "127.0.0.1";
    port = 8080;
    settings = {
      # Loading both models after boot takes a while.
      healthCheckTimeout = 600;

      # Adds llama-server's own output to the journal: model loads, errors and
      # per-request timings (the speed check in AGENTS.md).
      logToStdout = "both";

      # A dedicated server: load the pair at boot and never unload it (no ttl),
      # so no client waits for a model to load.
      hooks.on_startup.preload = [
        "qwen3.6-35b"
        "qwen3-coder-30b"
      ];

      models = {
        # The MTP build: the same model with its multi-token prediction
        # layers, which llama.cpp uses to draft tokens ahead and check them
        # in one pass, so the output is unchanged. 53 instead of 43 tokens/s
        # on gz302 (2026-11-27); images still work. The vision projector is
        # the one from the plain build, which still sits next to it.
        "qwen3.6-35b" = {
          cmd = server vulkan [
            "--model ${models}/qwen3.6-35b-a3b-mtp/Qwen3.6-35B-A3B-UD-Q8_K_XL.gguf"
            "--mmproj ${models}/qwen3.6-35b-a3b/mmproj-F16.gguf"
            "--ctx-size ${toString (config.local.llm.contextLength * slots)}"
            "--parallel ${toString slots}"
            "--spec-type draft-mtp"
            # Unsloth's setting and the fastest: 51.5 tokens/s on average,
            # against 49.5 for 1 and 49 for 3 (llama.cpp's default) and 43
            # without MTP; see devnotes.md.
            "--spec-draft-n-max 2"
            "--temp 1.0"
            "--repeat-penalty 1.0"
          ];
        };

        # OpenCode's model (local.llm.opencode.model). Q4 generated 51% faster
        # than Q8_0 on hn7306 with equal prompt speed. One slot: OpenCode is
        # its only user.
        "qwen3-coder-30b" = {
          cmd = server vulkan [
            "--model ${models}/qwen3-coder-30b-a3b/Qwen3-Coder-30B-A3B-Instruct-UD-Q4_K_XL.gguf"
            "--ctx-size ${toString config.local.llm.contextLength}"
            "--parallel 1"
            "--temp 0.7"
            "--top-k 20"
            "--top-p 0.8"
            "--repeat-penalty 1.05"
          ];
        };

        # On trial as OpenCode's model (2026-11-27): Qwen's agentic coder,
        # 80B with 3B active, the successor to qwen3-coder-30b. 46 GiB, so
        # it runs alone for now: loading it unloads the Qwen pair. If it
        # wins, it replaces qwen3-coder-30b in the group below (about
        # 93 GiB together). Sampling is the model card's recommendation.
        "qwen3-coder-next" = {
          cmd = server vulkan [
            "--model ${models}/qwen3-coder-next/Qwen3-Coder-Next-UD-Q4_K_XL.gguf"
            "--ctx-size ${toString config.local.llm.contextLength}"
            "--parallel 1"
            "--temp 1.0"
            "--top-p 0.95"
            "--top-k 40"
            "--repeat-penalty 1.0"
          ];
          ttl = 1800;
        };

        # The strongest open model that fits (2026-10-27): 179B, 6B active.
        # 87 GiB of weights, so it runs alone: loading it unloads the Qwen pair,
        # and the next Hermes or OpenCode request swaps the pair back. Not
        # preloaded. Sampling is Qwen's thinking-mode recommendation.
        "qwen3.8-flash-next" = {
          cmd = server vulkan [
            "--model ${models}/Qwen3.8-Flash-Next-GGUF/UD-IQ4_XS/Qwen3.8-Flash-Next-UD-IQ4_XS-00001-of-00003.gguf"
            "--ctx-size ${toString config.local.llm.contextLength}"
            "--parallel 1"
            "--temp 1.0"
            "--top-p 0.95"
            "--top-k 20"
            "--min-p 0.0"
            "--repeat-penalty 1.0"
          ];
          ttl = 1800;
        };

        # On trial (2026-12-03): Mistral's 119B MoE (Apache 2.0, March 2026),
        # one model for chat, coding (Devstral) and reasoning (Magistral), with
        # vision. A different family to compare against Qwen; about 33 tokens/s
        # reported on Strix Halo. UD-Q4_K_XL is 69 GiB, so it runs alone like
        # qwen3.8-flash-next. Reasoning is per request (reasoning_effort "none"
        # or "high"); the model card uses temperature 0.1 without it and 0.7
        # with it, and clients that send their own temperature override this.
        "mistral-small-4" = {
          cmd = server vulkan [
            "--model ${models}/mistral-small-4-119b/UD-Q4_K_XL/Mistral-Small-4-119B-2603-UD-Q4_K_XL-00001-of-00003.gguf"
            "--mmproj ${models}/mistral-small-4-119b/mmproj-F16.gguf"
            "--ctx-size ${toString config.local.llm.contextLength}"
            "--parallel 1"
            "--temp 0.1"
          ];
          ttl = 1800;
        };

        # On trial (2026-12-03), next to mistral-small-4. Q4_K_M is 75 GiB, so
        # it runs alone. Needs llama.cpp b12600 or later. No sampling flags:
        # the defaults from its GGUF apply until a recommendation is known.
        "ling-3.2-air" = {
          cmd = server vulkan [
            "--model ${models}/ling-3.2-air/Ling-3.2-air-Q4_K_M/Ling-3.2-air-Q4_K_M-00001-of-00003.gguf"
            "--mmproj ${models}/ling-3.2-air/mmproj-Ling-3.2-air-f16.gguf"
            "--ctx-size ${toString config.local.llm.contextLength}"
            "--parallel 1"
          ];
          ttl = 1800;
        };
      };

      # Both stay loaded together, about 64 GiB with context.
      groups.qwen = {
        swap = false;
        exclusive = true;
        members = [
          "qwen3.6-35b"
          "qwen3-coder-30b"
        ];
      };
    };
  };
}
