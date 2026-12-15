{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  inherit (lib)
    concatStringsSep
    makeBinPath
    mkEnableOption
    mkIf
    mkOption
    optional
    types
    ;

  cfg = config.programs.hyprosx;
  hyprosxLib = import ./lib.nix { inherit lib; };
  jsonFormat = pkgs.formats.json { };

  defaultPackage = pkgs.hyprosx or (pkgs.callPackage ./package.nix { });

  configJsonData = hyprosxLib.buildConfigJson cfg.settings;
  monitorConfigJsonData = hyprosxLib.buildMonitorConfigJson cfg.monitorSettings;
  userDefaults = hyprosxLib.buildUserDefaults cfg;

  # With `targets.darwin.copyApps`, Home Manager keeps a real copy of the app
  # under ~/Applications, and that copy is the one macOS grants Accessibility
  # to. Older Home Manager releases have no such option.
  copiesApps =
    lib.hasAttrByPath [ "targets" "darwin" "copyApps" ] options
    && config.targets.darwin.copyApps.enable;

  appPath =
    if copiesApps then
      "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}/HyprOsX.app"
    else
      "${cfg.package}/Applications/HyprOsX.app";

  agentPath = concatStringsSep ":" (
    optional (cfg.extraPackages != [ ]) (makeBinPath cfg.extraPackages)
    ++ [
      "${config.home.profileDirectory}/bin"
      "/etc/profiles/per-user/${config.home.username}/bin"
      "/run/current-system/sw/bin"
      "/nix/var/nix/profiles/default/bin"
    ]
    ++ hyprosxLib.standardSystemPaths
  );
in
{
  options.programs.hyprosx = {
    enable = mkEnableOption "HyprOsX tiling window manager";

    package = mkOption {
      type = types.nullOr types.package;
      default = defaultPackage;
      defaultText = lib.literalExpression "pkgs.hyprosx";
      description = ''
        The HyprOsX package to install. Set to `null` if HyprOsX is already
        installed outside Home Manager (for example via `nix-darwin` or
        Homebrew).
      '';
    };

    extraPackages = mkOption {
      type = types.listOf types.package;
      default = [ ];
      example = lib.literalExpression "[ pkgs.sketchybar pkgs.jq ]";
      description = ''
        Extra packages added to `PATH` for the HyprOsX launchd agent so bare
        commands in `runCommand` keybinds and `statusHookCommand` resolve.
      '';
    };

    launchd.enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Start HyprOsX at login with a launchd agent. launchd restarts it
        after a crash, but not after you quit it from the menu.

        When enabled, leave HyprOsX's in-app "Launch at login" off so
        startup is managed from one place.
      '';
    };
  }
  // hyprosxLib.mkSharedOptions { inherit jsonFormat; };

  config = mkIf cfg.enable {
    warnings = optional (cfg.showMenuBarIcon != null) "`programs.hyprosx.showMenuBarIcon` is deprecated. Use `programs.hyprosx.menuBarStyle` (\"full\", \"compact\" or \"hidden\").";

    assertions = [
      (lib.hm.assertions.assertPlatform "programs.hyprosx" pkgs lib.platforms.darwin)
      {
        assertion = cfg.launchd.enable -> cfg.package != null;
        message = "`programs.hyprosx.package` must not be `null` when `programs.hyprosx.launchd.enable = true`.";
      }
    ];

    home = {
      packages = mkIf (cfg.package != null) [ cfg.package ];

      # HyprOsX watches both files and reloads them when a switch re-points
      # the links, so no restart is needed
      file = {
        "Library/Application Support/HyprOsX/config.json" = mkIf (configJsonData != null) {
          source = jsonFormat.generate "hyprosx-config.json" configJsonData;
        };

        "Library/Application Support/HyprOsX/monitor-config.json" = mkIf (monitorConfigJsonData != null) {
          source = jsonFormat.generate "hyprosx-monitor-config.json" monitorConfigJsonData;
        };
      };

      # load the agent only once the copied app is in place
      activation.hyprosxAfterCopyApps = mkIf (cfg.launchd.enable && copiesApps) (
        lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "copyApps" ] ""
      );
    };

    targets.darwin.defaults."com.jhayonline.HyprOsX" = mkIf (userDefaults != { }) userDefaults;

    launchd.agents.hyprosx = mkIf (cfg.launchd.enable && cfg.package != null) {
      enable = true;
      config = {
        ProgramArguments = [ "${appPath}/Contents/MacOS/HyprOsX" ];
        ProcessType = "Interactive";
        KeepAlive = {
          SuccessfulExit = false;
        };
        RunAtLoad = true;
        EnvironmentVariables = {
          PATH = agentPath;
        };
      };
    };
  };
}
