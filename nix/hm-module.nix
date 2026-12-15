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

  cfg = config.programs.osxland;
  osxlandLib = import ./lib.nix { inherit lib; };
  jsonFormat = pkgs.formats.json { };

  defaultPackage = pkgs.osxland or (pkgs.callPackage ./package.nix { });

  configJsonData = osxlandLib.buildConfigJson cfg.settings;
  monitorConfigJsonData = osxlandLib.buildMonitorConfigJson cfg.monitorSettings;
  userDefaults = osxlandLib.buildUserDefaults cfg;

  # With `targets.darwin.copyApps`, Home Manager keeps a real copy of the app
  # under ~/Applications, and that copy is the one macOS grants Accessibility
  # to. Older Home Manager releases have no such option.
  copiesApps =
    lib.hasAttrByPath [ "targets" "darwin" "copyApps" ] options
    && config.targets.darwin.copyApps.enable;

  appPath =
    if copiesApps then
      "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}/OsXLand.app"
    else
      "${cfg.package}/Applications/OsXLand.app";

  agentPath = concatStringsSep ":" (
    optional (cfg.extraPackages != [ ]) (makeBinPath cfg.extraPackages)
    ++ [
      "${config.home.profileDirectory}/bin"
      "/etc/profiles/per-user/${config.home.username}/bin"
      "/run/current-system/sw/bin"
      "/nix/var/nix/profiles/default/bin"
    ]
    ++ osxlandLib.standardSystemPaths
  );
in
{
  options.programs.osxland = {
    enable = mkEnableOption "OsXLand tiling window manager";

    package = mkOption {
      type = types.nullOr types.package;
      default = defaultPackage;
      defaultText = lib.literalExpression "pkgs.osxland";
      description = ''
        The OsXLand package to install. Set to `null` if OsXLand is already
        installed outside Home Manager (for example via `nix-darwin` or
        Homebrew).
      '';
    };

    extraPackages = mkOption {
      type = types.listOf types.package;
      default = [ ];
      example = lib.literalExpression "[ pkgs.sketchybar pkgs.jq ]";
      description = ''
        Extra packages added to `PATH` for the OsXLand launchd agent so bare
        commands in `runCommand` keybinds and `statusHookCommand` resolve.
      '';
    };

    launchd.enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Start OsXLand at login with a launchd agent. launchd restarts it
        after a crash, but not after you quit it from the menu.

        When enabled, leave OsXLand's in-app "Launch at login" off so
        startup is managed from one place.
      '';
    };
  }
  // osxlandLib.mkSharedOptions { inherit jsonFormat; };

  config = mkIf cfg.enable {
    warnings = optional (cfg.showMenuBarIcon != null) "`programs.osxland.showMenuBarIcon` is deprecated. Use `programs.osxland.menuBarStyle` (\"full\", \"compact\" or \"hidden\").";

    assertions = [
      (lib.hm.assertions.assertPlatform "programs.osxland" pkgs lib.platforms.darwin)
      {
        assertion = cfg.launchd.enable -> cfg.package != null;
        message = "`programs.osxland.package` must not be `null` when `programs.osxland.launchd.enable = true`.";
      }
    ];

    home = {
      packages = mkIf (cfg.package != null) [ cfg.package ];

      # OsXLand watches both files and reloads them when a switch re-points
      # the links, so no restart is needed
      file = {
        "Library/Application Support/OsXLand/config.json" = mkIf (configJsonData != null) {
          source = jsonFormat.generate "osxland-config.json" configJsonData;
        };

        "Library/Application Support/OsXLand/monitor-config.json" = mkIf (monitorConfigJsonData != null) {
          source = jsonFormat.generate "osxland-monitor-config.json" monitorConfigJsonData;
        };
      };

      # load the agent only once the copied app is in place
      activation.osxlandAfterCopyApps = mkIf (cfg.launchd.enable && copiesApps) (
        lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "copyApps" ] ""
      );
    };

    targets.darwin.defaults."com.jhayonline.OsXLand" = mkIf (userDefaults != { }) userDefaults;

    launchd.agents.osxland = mkIf (cfg.launchd.enable && cfg.package != null) {
      enable = true;
      config = {
        ProgramArguments = [ "${appPath}/Contents/MacOS/OsXLand" ];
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
