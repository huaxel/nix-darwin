{
  config,
  lib,
  ...
}:

with lib;

let
  cfg = config.system.pkgInstallers;
  cleanup = config.system.pkgInstallersCleanup;

  packages = mapAttrsToList (name: package: package // { inherit name; }) cfg;

  stateNameOf = name: lib.strings.sanitizeDerivationName name;

  duplicateStateNames =
    let
      grouped = groupBy (package: stateNameOf package.name) packages;
    in
    filterAttrs (_: entries: length entries > 1) grouped;

  stateDir = "/var/db/nix-darwin/pkg-installers";

  renderInvocation =
    index: package:
    let
      # Interpolate (rather than toString) so local paths are copied to the
      # store: activation must not depend on files outside the closure, and the
      # state key must change when the XML contents change.
      choiceChanges = optionalString (package.choiceChanges != null) "${package.choiceChanges}";
      approval = optionalString (package.requiresApproval != null) package.requiresApproval;
      stateName = stateNameOf package.name;
      receiptArgs = concatStringsSep " " (map escapeShellArg package.receipts);
    in
    ''
      install_pkg \
        ${escapeShellArg package.name} \
        ${escapeShellArg stateName} \
        ${escapeShellArg package.pkg} \
        ${escapeShellArg package.version} \
        ${escapeShellArg choiceChanges} \
        ${escapeShellArg (boolToString package.requiresReboot)} \
        ${escapeShellArg approval} \
        ${escapeShellArg package.preInstall} \
        ${escapeShellArg package.postInstall} \
        ${escapeShellArg package.uninstall} \
        ${receiptArgs}
    '';
in
{
  meta.maintainers = [
    lib.maintainers.huaxel or "huaxel"
  ];

  options.system.pkgInstallersCleanup = mkOption {
    type = types.bool;
    default = false;
    description = ''
      When enabled, activation runs the persisted `uninstall` script for
      entries that are no longer present in `system.pkgInstallers`, then
      removes their state and uninstall script. No generic payload deletion is
      attempted when an entry has no uninstall script.
    '';
  };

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
              type = types.singleLineStr;
              default = "${config.package}";
              defaultText = literalExpression "package";
              example = literalExpression ''"''${pkgs.example-pkg}/Example.pkg"'';
              description = ''
                Path to the `.pkg` (or `.mpkg`) file or bundle directory passed
                to `installer -pkg`. The default only works when the `package`
                output is itself the installer; set this explicitly when the
                derivation output is a directory containing the `.pkg`.
              '';
            };

            receipts = mkOption {
              type = types.nonEmptyListOf types.singleLineStr;
              example = [ "com.example.package" ];
              description = ''
                `pkgutil` receipt identifiers to verify after installation and
                before skipping an already-installed payload.
              '';
            };

            version = mkOption {
              type = types.singleLineStr;
              default = lib.getVersion config.package;
              defaultText = literalExpression "lib.getVersion package";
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

            uninstall = mkOption {
              type = types.lines;
              default = "";
              description = ''
                Optional shell commands run when this entry is removed from
                `system.pkgInstallers` with `system.pkgInstallersCleanup`
                enabled. The script is persisted in the state directory while
                this entry is configured so it remains available after removal.
                Use it for package-specific cleanup such as booting out launchd
                services, forgetting receipts, or deleting `/Library` paths.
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
    assertions = [
      {
        assertion = duplicateStateNames == { };
        message =
          "system.pkgInstallers entries must sanitize to unique state names; collisions: "
          + concatStringsSep ", " (
            mapAttrsToList (
              stateName: entries: "${stateName} (${concatStringsSep ", " (map (entry: entry.name) entries)})"
            ) duplicateStateNames
          );
      }
    ];

    system.activationScripts.pkgInstallers.text = optionalString (cfg != { } || cleanup) ''
      pkg_installers_state_dir="''${PKG_INSTALLERS_STATE_DIR:-${stateDir}}"
      mkdir -p "$pkg_installers_state_dir"
      chmod 700 "$pkg_installers_state_dir"
      cleanup_enabled=${escapeShellArg (boolToString cleanup)}
      desired_state_names=( ${
        concatStringsSep " " (map (package: escapeShellArg (stateNameOf package.name)) packages)
      } )

      persist_pkg_uninstall() {
        local uninstall_file="$1"
        local uninstall="$2"
        if [[ -n "$uninstall" ]]; then
          (umask 077; printf '%s\n' "$uninstall" > "$uninstall_file.tmp")
          mv "$uninstall_file.tmp" "$uninstall_file"
        else
          rm -f "$uninstall_file"
        fi
      }

      install_pkg() {
        local name="$1"
        local state_name="$2"
        local pkg_path="$3"
        local version="$4"
        local choices="$5"
        local requires_reboot="$6"
        local approval="$7"
        local pre_install="$8"
        local post_install="$9"
        local uninstall="''${10}"
        shift 10

        local receipts=( "$@" )
        local state_file="$pkg_installers_state_dir/$state_name.state"
        local uninstall_file="$pkg_installers_state_dir/$state_name.uninstall"
        local state_value="$pkg_path|$version|$choices"

        if [[ -f "$state_file" ]] && [[ "$(cat "$state_file")" == "$state_value" ]]; then
          local missing_receipt=0
          local receipt
          for receipt in "''${receipts[@]}"; do
            if ! pkgutil --pkg-info "$receipt" >/dev/null 2>&1; then
              missing_receipt=1
              break
            fi
          done
          if (( missing_receipt == 0 )); then
            persist_pkg_uninstall "$uninstall_file" "$uninstall"
            return 0
          fi
        fi

        if [[ ! -f "$pkg_path" && ! ( -d "$pkg_path" && ( "$pkg_path" == *.pkg || "$pkg_path" == *.mpkg ) ) ]]; then
          echo >&2 "pkg-installers: package file for $name does not exist: $pkg_path"
          return 1
        fi

        echo "pkg-installers: installing $name ($version)" >&2
        if [[ -n "$pre_install" ]]; then
          if ! PKG_INSTALLER_NAME="$name" PKG_INSTALLER_PATH="$pkg_path" PKG_INSTALLER_VERSION="$version" \
            "$BASH" -e -o pipefail -c "$pre_install"; then
            echo >&2 "pkg-installers: preInstall hook failed for $name"
            return 1
          fi
        fi

        if [[ -n "$choices" ]]; then
          if [[ ! -f "$choices" ]]; then
            echo >&2 "pkg-installers: choice changes file for $name does not exist: $choices"
            return 1
          fi
          if ! installer -pkg "$pkg_path" -target / -applyChoiceChangesXML "$choices"; then
            echo >&2 "pkg-installers: failed to install $name"
            return 1
          fi
        else
          if ! installer -pkg "$pkg_path" -target /; then
            echo >&2 "pkg-installers: failed to install $name"
            return 1
          fi
        fi

        local receipt
        for receipt in "''${receipts[@]}"; do
          if ! pkgutil --pkg-info "$receipt" >/dev/null 2>&1; then
            echo >&2 "pkg-installers: $name did not register receipt $receipt"
            return 1
          fi
        done

        if [[ -n "$post_install" ]]; then
          if ! PKG_INSTALLER_NAME="$name" PKG_INSTALLER_PATH="$pkg_path" PKG_INSTALLER_VERSION="$version" \
            "$BASH" -e -o pipefail -c "$post_install"; then
            echo >&2 "pkg-installers: postInstall hook failed for $name"
            return 1
          fi
        fi

        persist_pkg_uninstall "$uninstall_file" "$uninstall"
        (umask 077; printf '%s\n' "$state_value" > "$state_file.tmp")
        mv "$state_file.tmp" "$state_file"

        if [[ "$requires_reboot" == "true" ]]; then
          echo >&2 "pkg-installers: note: $name may require a reboot to take effect"
        fi
        if [[ -n "$approval" ]]; then
          echo >&2 "pkg-installers: note: $name may require manual approval: $approval"
        fi
      }

      cleanup_pkg_installers() {
        local state_file state_name desired_name desired uninstall_file
        for state_file in "$pkg_installers_state_dir"/*.state; do
          [[ -e "$state_file" ]] || continue
          state_name="''${state_file##*/}"
          state_name="''${state_name%.state}"
          desired=0
          for desired_name in "''${desired_state_names[@]+"''${desired_state_names[@]}"}"; do
            if [[ "$state_name" == "$desired_name" ]]; then
              desired=1
              break
            fi
          done
          if (( desired )); then
            continue
          fi
          echo "pkg-installers: removing $state_name" >&2
          uninstall_file="$pkg_installers_state_dir/$state_name.uninstall"
          if [[ -f "$uninstall_file" ]]; then
            if ! PKG_INSTALLER_NAME="$state_name" "$BASH" -e -o pipefail "$uninstall_file"; then
              echo >&2 "pkg-installers: failed to uninstall $state_name"
              return 1
            fi
          else
            echo >&2 "pkg-installers: no uninstall script recorded for $state_name"
          fi
          rm -f "$state_file" "$uninstall_file"
        done
      }

      if [[ "$cleanup_enabled" == "true" ]]; then
        cleanup_pkg_installers
      fi

      ${concatStringsSep "\n" (imap0 renderInvocation packages)}
    '';
  };
}
