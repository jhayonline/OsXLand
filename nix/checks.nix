{
  pkgs,
  osxland,
  projectYml ? ../project.yml,
}:
let
  inherit (pkgs) lib;
  osxlandLib = import ./lib.nix { inherit lib; };

  assertEq =
    name: actual: expected:
    if actual == expected then
      true
    else
      throw "osxland check '${name}' failed:\n  actual:   ${builtins.toJSON actual}\n  expected: ${builtins.toJSON expected}";

  projectText = builtins.readFile projectYml;
  projectVersionMatch = builtins.match ".*MARKETING_VERSION:[[:space:]]*\"([0-9A-Za-z._+-]+)\".*" projectText;
  projectVersion =
    if projectVersionMatch == null then
      throw "nix/checks.nix: failed to parse MARKETING_VERSION from ${toString projectYml}"
    else
      builtins.head projectVersionMatch;
in
{
  package = osxland;

  version-sync =
    assert assertEq "cask version matches project.yml MARKETING_VERSION" osxland.version projectVersion;
    pkgs.runCommand "osxland-version-sync" { } ''
      printf '%s\n' ${lib.escapeShellArg osxland.version} > "$out"
    '';

  lib-json =
    assert assertEq "empty settings returns null" (osxlandLib.buildConfigJson { }) null;
    assert assertEq "all-null settings returns null" (osxlandLib.buildConfigJson { a = null; }) null;
    assert assertEq "empty monitorSettings returns null" (osxlandLib.buildMonitorConfigJson { }) null;
    assert assertEq "partial settings populates the version and the 4 strict SavedConfig core keys"
      (osxlandLib.buildConfigJson {
        gapSize = 14;
        dropped = null;
      })
      {
        version = 2;
        keybinds = [ ];
        gapSize = 14;
        outerPadding = 8;
        enabled = true;
      };
    assert assertEq "settings.version overrides the default"
      (osxlandLib.buildConfigJson { version = 3; }).version
      3;
    assert assertEq "a floating rule with match = null fails evaluation"
      (builtins.tryEval (
        builtins.deepSeq (osxlandLib.buildConfigJson {
          floatingRules = [
            {
              bundleID = "us.zoom.xos";
              action = "float";
              match = null;
            }
          ];
        }) true
      )).success
      false;
    assert assertEq "a floating rule with no match stays an app rule"
      (osxlandLib.buildConfigJson {
        floatingRules = [
          {
            bundleID = "us.zoom.xos";
            action = "float";
          }
        ];
      }).floatingRules
      [
        {
          bundleID = "us.zoom.xos";
          action = "float";
        }
      ];
    assert assertEq "nulls stripped recursively in lists and nested attrsets"
      (osxlandLib.filterNullsRecursive {
        items = [
          1
          null
          {
            keep = "yes";
            drop = null;
          }
        ];
      })
      {
        items = [
          1
          { keep = "yes"; }
        ];
      };
    assert assertEq "showMenuBarIcon maps to menuBarStyle"
      (osxlandLib.buildUserDefaults {
        showDockIcon = null;
        menuBarStyle = null;
        updatesManagedExternally = null;
        showMenuBarIcon = false;
      })
      { menuBarStyle = "hidden"; };
    assert assertEq "menuBarStyle wins over showMenuBarIcon"
      (osxlandLib.buildUserDefaults {
        showDockIcon = true;
        menuBarStyle = "compact";
        updatesManagedExternally = null;
        showMenuBarIcon = false;
      })
      {
        showDockIcon = true;
        menuBarStyle = "compact";
      };
    assert assertEq "updatesManagedExternally writes the defaults key"
      (osxlandLib.buildUserDefaults {
        showDockIcon = null;
        menuBarStyle = null;
        updatesManagedExternally = true;
        showMenuBarIcon = null;
      })
      { OsXLandUpdatesManagedExternally = true; };
    pkgs.runCommand "osxland-lib-json-check" { } ''
      touch "$out"
    '';
}
