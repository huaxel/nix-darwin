{ config, lib, ... }:

with lib;

let
  cfg = config.system.fileFlags;

  relativePaths = filter (path: !(hasPrefix "/" path)) (attrNames cfg);

  chflagsCommands = concatStringsSep "\n" (
    mapAttrsToList (path: flags: ''
      if [[ -e "''${FILE_FLAGS_ROOT:-}"${escapeShellArg path} ]]; then
        printf >&2 'setting file flags on %s...\n' ${escapeShellArg path}
        /usr/bin/chflags ${escapeShellArg flags} "''${FILE_FLAGS_ROOT:-}"${escapeShellArg path}
      fi
    '') cfg
  );
in
{
  meta.maintainers = [
    lib.maintainers.huaxel or "huaxel"
  ];

  options.system.fileFlags = mkOption {
    type = types.attrsOf types.nonEmptyStr;
    default = { };
    example = literalExpression ''
      {
        "/Users/alice/Library" = "nohidden";
        "/Volumes" = "nohidden";
      }
    '';
    description = ''
      File flags to set with {command}`chflags` during system activation,
      mapping absolute paths to flags such as `"nohidden"` or
      `"uchg,nodump"`. See {manpage}`chflags(1)` for the supported keywords.

      Paths that do not exist are skipped; this option does not create them.
      Flags are only applied, never reverted: removing an entry leaves the
      flags on the path as they are, so set the opposite flag (for example
      `"hidden"` after `"nohidden"`) to undo a change.
    '';
  };

  config = {
    assertions = [
      {
        assertion = relativePaths == [ ];
        message = "system.fileFlags paths must be absolute: ${concatStringsSep ", " relativePaths}";
      }
    ];

    system.activationScripts.fileFlags.text = mkIf (cfg != { }) ''
      # Set file flags
      echo >&2 "setting file flags..."
      ${chflagsCommands}
    '';
  };
}
