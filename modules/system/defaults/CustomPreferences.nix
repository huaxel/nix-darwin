{ config, lib, ... }:

with lib;

let
  valueType =
    with lib.types;
    nullOr (oneOf [
      bool
      int
      float
      str
      path
      (attrsOf valueType)
      (listOf valueType)
    ])
    // {
      description = "plist value";
    };
  defaultsType = types.submodule {
    freeformType = valueType;
  };
in
{
  options = {
    system.defaults.CustomUserPreferences = mkOption {
      type = defaultsType;
      default = { };
      example = {
        "NSGlobalDomain" = {
          "TISRomanSwitchState" = 1;
        };
        "com.apple.Safari" = {
          "com.apple.Safari.ContentPageGroupIdentifier.WebKit2DeveloperExtrasEnabled" = true;
        };
      };
      description = ''
        Sets custom user preferences
      '';
    };

    system.defaults.CustomSystemPreferences = mkOption {
      type = defaultsType;
      default = { };
      example = {
        "NSGlobalDomain" = {
          "TISRomanSwitchState" = 1;
        };
        "com.apple.Safari" = {
          "com.apple.Safari.ContentPageGroupIdentifier.WebKit2DeveloperExtrasEnabled" = true;
        };
      };
      description = ''
        Sets custom system preferences
      '';
    };

    system.defaults.deleteUserPreferences = mkOption {
      type = types.attrsOf (types.listOf types.str);
      default = { };
      example = {
        "com.apple.LaunchServices" = [ "LSQuarantine" ];
      };
      description = ''
        User preference keys to remove with {command}`defaults delete` during
        activation. Keys are grouped by preference domain. Missing keys are
        ignored, and deletions run before writes so
        {option}`system.defaults.CustomUserPreferences` can still set a key.
      '';
    };

    system.defaults.deleteSystemPreferences = mkOption {
      type = types.attrsOf (types.listOf types.str);
      default = { };
      example = {
        "/Library/Preferences/com.apple.SoftwareUpdate" = [ "AutomaticCheckEnabled" ];
      };
      description = ''
        System preference keys to remove with {command}`defaults delete` during
        activation. Keys are grouped by preference domain. Missing keys are
        ignored, and deletions run before writes so
        {option}`system.defaults.CustomSystemPreferences` can still set a key.
      '';
    };

  };
}
