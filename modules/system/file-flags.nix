{ config, lib, ... }:

with lib;

let
  cfg = config.system.fileFlags;

  chflagsCommands = concatStringsSep "\n" (
    mapAttrsToList (path: flags: ''
      if [[ -e ${escapeShellArg path} ]]; then
        printf >&2 'setting file flags on %s...\n' ${escapeShellArg path}
        /usr/bin/chflags ${escapeShellArg flags} ${escapeShellArg path}
      fi
    '') cfg
  );
in
{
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
      `"uchg,nodump"`. Paths that do not exist are skipped; this option does
      not create them.
    '';
  };

  config.system.activationScripts.fileFlags.text = mkIf (cfg != { }) ''
    # Set file flags
    echo >&2 "setting file flags..."
    ${chflagsCommands}
  '';
}
