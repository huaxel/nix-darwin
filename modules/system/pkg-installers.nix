{
  config,
  lib,
  ...
}:

with lib;

let
  cfg = config.system.pkgInstallers;

  packages = mapAttrsToList (name: package: package // { inherit name; }) cfg;

  stateDir = "/var/db/nix-darwin/pkg-installers";

  renderHooks = index: package: ''
    pkg_pre_${toString index}() {
      ${if package.preInstall == "" then ":" else package.preInstall}
    }

    pkg_post_${toString index}() {
      ${if package.postInstall == "" then ":" else package.postInstall}
    }
  '';

  renderInvocation =
    index: package:
    let
      choiceChanges = optionalString (package.choiceChanges != null) (toString package.choiceChanges);
      approval = optionalString (package.requiresApproval != null) package.requiresApproval;
      stateName = lib.strings.sanitizeDerivationName package.name;
      receiptArgs = concatStringsSep " " (map escapeShellArg package.receipts);
    in
    ''
      install_pkg \
        ${toString index} \
        ${escapeShellArg package.name} \
        ${escapeShellArg stateName} \
        ${escapeShellArg package.pkg} \
        ${escapeShellArg package.version} \
        ${escapeShellArg choiceChanges} \
        ${escapeShellArg (boolToString package.requiresReboot)} \
        ${escapeShellArg approval} \
        ${receiptArgs}
    '';
in
{
  options.system.pkgInstallers = mkOption {
    type = types.attrsOf (
      types.submodule (
        { config, ... }:
        {
          options = {
            package = mkOption {
              type = types.package;
              description = ''
                Package containing the macOS installer payload. Usually the
                derivation output is the `.pkg` file, or a directory holding it.
              '';
            };

            pkg = mkOption {
              type = types.str;
              default = "${config.package}";
              defaultText = literalExpression "package";
              description = ''
                Path to the `.pkg` file passed to `installer -pkg`.
              '';
            };

            receipts = mkOption {
              type = types.nonEmptyListOf types.str;
              example = [ "com.example.package" ];
              description = ''
                `pkgutil` receipt identifiers to verify after installation and
                before skipping an already-installed payload.
              '';
            };

            version = mkOption {
              type = types.str;
              default = "";
              description = ''
                Version recorded in the installer state file. Together with the
                package store path, it determines whether activation reruns
                the installer.
              '';
            };

            choiceChanges = mkOption {
              type = types.nullOr types.path;
              default = null;
              description = ''
                Optional XML file passed to
                `installer -applyChoiceChangesXML` for selectable package
                components.
              '';
            };

            requiresReboot = mkOption {
              type = types.bool;
              default = false;
              description = ''
                Warn after installation that a reboot may be required. The
                module does not reboot automatically.
              '';
            };

            requiresApproval = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = ''
                Optional manual approval instructions printed after
                installation, for example for system extensions or kexts.
              '';
            };

            preInstall = mkOption {
              type = types.lines;
              default = "";
              description = ''
                Optional shell commands run before installing this payload when
                the state or receipts indicate a (re)installation is needed.
                `PKG_INSTALLER_NAME`, `PKG_INSTALLER_PATH`, and
                `PKG_INSTALLER_VERSION` are exported for the hook.
              '';
            };

            postInstall = mkOption {
              type = types.lines;
              default = "";
              description = ''
                Optional shell commands run after installation and receipt
                verification, before the state file is updated.
              '';
            };
          };
        }
      )
    );
    default = { };
    example = literalExpression ''
      {
        example = {
          package = pkgs.example-pkg;
          receipts = [ "com.example.pkg" ];
          version = "1.2.3";
        };
      }
    '';
    description = ''
      Declarative macOS `.pkg` installers run during system activation.
      Installation is tracked in
      `/var/db/nix-darwin/pkg-installers/<name>.state` and is skipped when
      the recorded store path and version match and every receipt exists.

      Package postinstall scripts and system-extension/kext approval remain
      macOS-managed side effects. This module does not automatically reboot
      or approve extensions.
    '';
  };

  config = {
    system.activationScripts.pkgInstallers.text = optionalString (cfg != { }) ''
      pkg_installers_state_dir=${escapeShellArg stateDir}
      mkdir -p "$pkg_installers_state_dir"

      install_pkg() {
        local index="$1"
        local name="$2"
        local state_name="$3"
        local pkg_path="$4"
        local version="$5"
        local choices="$6"
        local requires_reboot="$7"
        local approval="$8"
        shift 8

        local receipts=( "$@" )
        local state_file="$pkg_installers_state_dir/$state_name.state"
        local state_value="$pkg_path|$version"

        if [[ -f "$state_file" ]] && [[ "$(cat "$state_file")" == "$state_value" ]]; then
          local missing_receipt=0
          local receipt
          for receipt in "''${receipts[@]}"; do
            if ! /usr/sbin/pkgutil --pkg-info "$receipt" >/dev/null 2>&1; then
              missing_receipt=1
              break
            fi
          done
          if (( missing_receipt == 0 )); then
            return 0
          fi
        fi

        if [[ ! -f "$pkg_path" ]]; then
          echo >&2 "pkg-installers: package file for $name does not exist: $pkg_path"
          return 1
        fi

        echo "pkg-installers: installing $name ($version)" >&2
        export PKG_INSTALLER_NAME="$name"
        export PKG_INSTALLER_PATH="$pkg_path"
        export PKG_INSTALLER_VERSION="$version"
        "pkg_pre_$index"

        if [[ -n "$choices" ]]; then
          if [[ ! -f "$choices" ]]; then
            echo >&2 "pkg-installers: choice changes file for $name does not exist: $choices"
            return 1
          fi
          if ! /usr/sbin/installer -pkg "$pkg_path" -target / -applyChoiceChangesXML "$choices"; then
            echo >&2 "pkg-installers: failed to install $name"
            return 1
          fi
        else
          if ! /usr/sbin/installer -pkg "$pkg_path" -target /; then
            echo >&2 "pkg-installers: failed to install $name"
            return 1
          fi
        fi

        local receipt
        for receipt in "''${receipts[@]}"; do
          if ! /usr/sbin/pkgutil --pkg-info "$receipt" >/dev/null 2>&1; then
            echo >&2 "pkg-installers: $name did not register receipt $receipt"
            return 1
          fi
        done

        "pkg_post_$index"
        printf '%s\n' "$state_value" > "$state_file.tmp"
        mv "$state_file.tmp" "$state_file"

        if [[ "$requires_reboot" == "true" ]]; then
          echo >&2 "pkg-installers: note: $name may require a reboot to take effect"
        fi
        if [[ -n "$approval" ]]; then
          echo >&2 "pkg-installers: note: $name may require manual approval: $approval"
        fi
      }

      ${concatStringsSep "\n" (imap0 renderHooks packages)}
      ${concatStringsSep "\n" (imap0 renderInvocation packages)}
    '';
  };
}
