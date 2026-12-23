{
  config,
  lib,
  pkgs,
  ...
}:

with lib;

let
  cfg = config.system.applicationInstallers;
  cleanup = config.system.applicationInstallersCleanup;
  primaryUser = config.system.primaryUser;

  apps = mapAttrsToList (name: app: app // { inherit name; }) cfg;

  stateNameOf = name: lib.strings.sanitizeDerivationName name;

  normalizeDir =
    dir:
    let
      stripped = lib.strings.removeSuffix "/" dir;
    in
    if stripped == "" then
      if hasPrefix "/" dir then "/" else ""
    else if hasSuffix "/" stripped then
      normalizeDir stripped
    else
      stripped;

  destBundlePathOf = app: "${normalizeDir app.destination}/${baseNameOf app.bundle}";

  duplicateStateNames =
    let
      grouped = groupBy (app: stateNameOf app.name) apps;
    in
    filterAttrs (_: entries: length entries > 1) grouped;

  duplicateDestinations =
    let
      grouped = groupBy destBundlePathOf apps;
    in
    filterAttrs (_: entries: length entries > 1) grouped;

  invalidBundleNames = filter (
    app:
    let
      parts = splitString "/" app.bundle;
    in
    !(hasSuffix ".app" app.bundle)
    || baseNameOf app.bundle == ".app"
    || hasPrefix "/" app.bundle
    || elem ".." parts
  ) apps;

  invalidDestinations = filter (
    app:
    let
      norm = normalizeDir app.destination;
    in
    !(hasPrefix "/" norm)
    || norm == "/"
    || norm == "/Applications/Nix Apps"
    || elem ".." (splitString "/" norm)
  ) apps;

  stateDir = "/var/db/nix-darwin/application-installers";

  renderInvocation =
    app:
    let
      stateName = stateNameOf app.name;
      effectiveOwner =
        if app.owner != null then
          app.owner
        else if app.autoUpdates && primaryUser != null then
          primaryUser
        else
          "";
      approval = optionalString (app.requiresApproval != null) app.requiresApproval;
    in
    ''
      install_app \
        ${escapeShellArg app.name} \
        ${escapeShellArg stateName} \
        ${escapeShellArg "${app.source}"} \
        ${escapeShellArg app.bundle} \
        ${escapeShellArg (normalizeDir app.destination)} \
        ${escapeShellArg app.version} \
        ${escapeShellArg (boolToString app.autoUpdates)} \
        ${escapeShellArg effectiveOwner} \
        ${escapeShellArg (boolToString app.verifySignature)} \
        ${escapeShellArg approval} \
        ${escapeShellArg app.uninstall} \
        ${escapeShellArg (boolToString app.adoptExisting)}
    '';
in
{
  meta.maintainers = [
    lib.maintainers.huaxel or "huaxel"
  ];

  options.system.applicationInstallersCleanup = mkOption {
    type = types.bool;
    default = false;
    description = ''
      When enabled, activation removes entries that are no longer present in
      `system.applicationInstallers`. If an `autoUpdates` bundle has drifted
      from its recorded version, both its `uninstall` script and bundle
      deletion are skipped so vendor-updated apps are not broken. Otherwise
      the persisted `uninstall` script is run and the bundle is removed. User
      data in `~/Library` is never touched.
    '';
  };

  options.system.applicationInstallers = mkOption {
    type = types.attrsOf (
      types.submodule (
        { config, ... }:
        {
          options = {
            source = mkOption {
              type = types.package;
              description = ''
                Derivation containing the unmodified `.app` bundle.
              '';
            };

            bundle = mkOption {
              type = types.singleLineStr;
              example = "Example.app";
              description = ''
                Path to the `.app` bundle relative to `source`.
              '';
            };

            destination = mkOption {
              type = types.singleLineStr;
              default = "/Applications";
              description = ''
                Absolute directory where the `.app` bundle is copied. Must not
                be `/` or `/Applications/Nix Apps`.
              '';
            };

            version = mkOption {
              type = types.singleLineStr;
              default = lib.getVersion config.source;
              defaultText = literalExpression "lib.getVersion source";
              description = ''
                Pinned version recorded in the manifest and used for update and
                drift detection.
              '';
            };

            autoUpdates = mkOption {
              type = types.bool;
              default = false;
              description = ''
                Delegate updates to the application's built-in updater (such as
                Sparkle). When `true`, nix-darwin installs the bundle only when
                the destination does not exist, leaves existing copies in place
                while reporting version drift, and keeps the bundle writable.
                To force a reinstall from Nix, remove the destination bundle or
                temporarily set `autoUpdates = false`.
              '';
            };

            owner = mkOption {
              type = types.nullOr types.singleLineStr;
              default = null;
              description = ''
                Optional local user account to own the installed `.app` bundle.
                When `null` and `autoUpdates` is `true`, defaults to
                `system.primaryUser` if set so in-place self-updates can write
                to the bundle.
              '';
            };

            verifySignature = mkOption {
              type = types.bool;
              default = true;
              description = ''
                Verify the source `.app` bundle with
                `codesign --verify --strict` when `codesign` is available and
                the bundle is signed.
              '';
            };

            adoptExisting = mkOption {
              type = types.bool;
              default = false;
              description = ''
                Whether to take over a bundle that already exists at the
                destination but was not installed by this entry (for example a
                manually installed copy). By default activation fails instead
                of replacing it, because an adopted bundle is replaced now and
                deleted by {option}`system.applicationInstallersCleanup` later.
              '';
            };

            requiresApproval = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = ''
                Optional manual approval instructions printed after
                installation, for example for TCC permissions or login items.
              '';
            };

            uninstall = mkOption {
              type = types.lines;
              default = "";
              description = ''
                Optional shell commands persisted while this entry is
                configured and run before removing the bundle when the entry is
                removed with `system.applicationInstallersCleanup` enabled.
                `APPLICATION_INSTALLER_NAME` is exported with the sanitized
                state name.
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
          source = pkgs.example-app;
          bundle = "Example.app";
          version = "1.2.3";
          autoUpdates = true;
        };
      }
    '';
    description = ''
      Declarative macOS `.app` bundle installers materialized from Nix
      derivations into `/Applications` (or a configured destination directory),
      with manifest tracking in
      `/var/db/nix-darwin/application-installers/<name>.state`, staged
      replacement with rollback, optional `autoUpdates` delegation, and opt-in
      cleanup.
    '';
  };

  config = {
    assertions = [
      {
        assertion = duplicateStateNames == { };
        message =
          "system.applicationInstallers entries must sanitize to unique state names; collisions: "
          + concatStringsSep ", " (
            mapAttrsToList (
              stateName: entries: "${stateName} (${concatStringsSep ", " (map (entry: entry.name) entries)})"
            ) duplicateStateNames
          );
      }
      {
        assertion = duplicateDestinations == { };
        message =
          "system.applicationInstallers entries must have unique destination bundle paths; collisions: "
          + concatStringsSep ", " (
            mapAttrsToList (
              dest: entries: "${dest} (${concatStringsSep ", " (map (entry: entry.name) entries)})"
            ) duplicateDestinations
          );
      }
      {
        assertion = invalidBundleNames == [ ];
        message =
          "system.applicationInstallers `bundle` must be a relative path ending in `.app` without `..`: "
          + concatStringsSep ", " (map (app: "${app.name} (${app.bundle})") invalidBundleNames);
      }
      {
        assertion = invalidDestinations == [ ];
        message =
          "system.applicationInstallers `destination` must be an absolute path (not `/`, `/Applications/Nix Apps`, or containing `..`): "
          + concatStringsSep ", " (map (app: "${app.name} (${app.destination})") invalidDestinations);
      }
    ];

    system.activationScripts.applicationInstallers.text = optionalString (cfg != { } || cleanup) ''
      app_installers_state_dir="''${APPLICATION_INSTALLERS_STATE_DIR:-${stateDir}}"
      mkdir -p "$app_installers_state_dir"
      chmod 700 "$app_installers_state_dir"
      app_cleanup_enabled=${escapeShellArg (boolToString cleanup)}
      app_desired_state_names=( ${
        concatStringsSep " " (map (app: escapeShellArg (stateNameOf app.name)) apps)
      } )
      app_seen_bundle_ids=()

      app_read_state_field() {
        local file="$1"
        local key="$2"
        if [[ -f "$file" ]]; then
          grep -m1 "^''${key}=" "$file" | cut -d= -f2- || true
        fi
      }

      app_read_plist_key() {
        local plist="$1"
        local key="$2"
        local plist_buddy=""
        if command -v PlistBuddy >/dev/null 2>&1; then
          plist_buddy="$(command -v PlistBuddy)"
        elif [[ -x /usr/libexec/PlistBuddy ]]; then
          plist_buddy="/usr/libexec/PlistBuddy"
        fi
        if [[ -n "$plist_buddy" && -f "$plist" ]]; then
          "$plist_buddy" -c "Print :$key" "$plist" 2>/dev/null || true
        fi
      }

      app_persist_uninstall() {
        local uninstall_file="$1"
        local uninstall="$2"
        if [[ -n "$uninstall" ]]; then
          (umask 077; printf '%s\n' "$uninstall" > "$uninstall_file.tmp")
          mv "$uninstall_file.tmp" "$uninstall_file"
        else
          rm -f "$uninstall_file"
        fi
      }

      app_copy_bundle() {
        local src="$1"
        local dst="$2"
        if command -v ditto >/dev/null 2>&1; then
          ditto "$src" "$dst"
        else
          ${lib.getExe pkgs.rsync} \
            --recursive \
            --perms \
            --links \
            --copy-unsafe-links \
            "$src/" "$dst/"
        fi
      }

      app_register_ls() {
        local bundle="$1"
        local lsregister=""
        if command -v lsregister >/dev/null 2>&1; then
          lsregister="$(command -v lsregister)"
        elif [[ -x /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister ]]; then
          lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        fi
        if [[ -n "$lsregister" ]]; then
          "$lsregister" -f "$bundle" >/dev/null 2>&1 || true
        fi
      }

      app_write_state() {
        local state_file="$1"
        local source_path="$2"
        local version="$3"
        local dest_bundle="$4"
        local bundle_id="$5"
        local auto_updates="$6"
        (
          umask 077
          {
            printf 'source=%s\n' "$source_path"
            printf 'version=%s\n' "$version"
            printf 'dest=%s\n' "$dest_bundle"
            printf 'bundle_id=%s\n' "$bundle_id"
            printf 'auto_updates=%s\n' "$auto_updates"
          } > "$state_file.tmp"
        )
        mv "$state_file.tmp" "$state_file"
      }

      install_app() {
        local name="$1"
        local state_name="$2"
        local source_path="$3"
        local bundle_rel="$4"
        local dest_dir="$5"
        local version="$6"
        local auto_updates="$7"
        local owner="$8"
        local verify_sig="$9"
        local approval="''${10}"
        local uninstall="''${11}"
        local adopt_existing="''${12}"

        if [[ -n "''${APPLICATION_INSTALLERS_DEST_DIR:-}" ]]; then
          dest_dir="$APPLICATION_INSTALLERS_DEST_DIR"
        fi

        local src_bundle="$source_path/$bundle_rel"
        local bundle_base="''${bundle_rel##*/}"
        local dest_bundle="''${dest_dir%/}/$bundle_base"
        local state_file="$app_installers_state_dir/$state_name.state"
        local uninstall_file="$app_installers_state_dir/$state_name.uninstall"

        if [[ ! -d "$src_bundle" || "$src_bundle" != *.app ]]; then
          echo >&2 "application-installers: source bundle for $name does not exist: $src_bundle"
          return 1
        fi

        local src_plist="$src_bundle/Contents/Info.plist"
        local bundle_id=""
        local src_plist_version=""
        if [[ -f "$src_plist" ]]; then
          bundle_id="$(app_read_plist_key "$src_plist" CFBundleIdentifier)"
          src_plist_version="$(app_read_plist_key "$src_plist" CFBundleShortVersionString)"
        fi
        if [[ -z "$version" && -n "$src_plist_version" ]]; then
          version="$src_plist_version"
        fi

        if [[ -n "$bundle_id" ]]; then
          local seen_id
          for seen_id in "''${app_seen_bundle_ids[@]+"''${app_seen_bundle_ids[@]}"}"; do
            if [[ "$seen_id" == "$bundle_id" ]]; then
              echo >&2 "application-installers: duplicate CFBundleIdentifier '$bundle_id' for $name"
              return 1
            fi
          done
          app_seen_bundle_ids+=( "$bundle_id" )
        fi

        # Never replace (and later clean up) a bundle this entry did not install
        # unless the user explicitly opts in.
        if [[ ( -e "$dest_bundle" || -L "$dest_bundle" ) && "$adopt_existing" != "true" ]]; then
          if [[ ! -f "$state_file" || "$(app_read_state_field "$state_file" dest)" != "$dest_bundle" ]]; then
            echo >&2 "application-installers: refusing to replace $dest_bundle for $name: it was not installed by nix-darwin"
            echo >&2 "application-installers: remove it, or set system.applicationInstallers.$name.adoptExisting = true"
            return 1
          fi
        fi

        if [[ "$auto_updates" == "true" && -d "$dest_bundle" ]]; then
          local prev_auto installed_version=""
          prev_auto="$(app_read_state_field "$state_file" auto_updates)"
          if [[ -f "$dest_bundle/Contents/Info.plist" ]]; then
            installed_version="$(app_read_plist_key "$dest_bundle/Contents/Info.plist" CFBundleShortVersionString)"
          fi
          if [[ "$prev_auto" != "true" ]]; then
            chmod -R u+w "$dest_bundle"
            if [[ -n "$owner" && "$(id -u)" -eq 0 ]]; then
              chown -R "$owner" "$dest_bundle"
            fi
          fi
          if [[ -n "$version" && -n "$installed_version" && "$installed_version" != "$version" ]]; then
            echo >&2 "application-installers: note: $name drifted (installed $installed_version, pinned $version); skipping because autoUpdates is enabled"
          fi
          app_persist_uninstall "$uninstall_file" "$uninstall"
          if [[ ! -f "$state_file" || "$prev_auto" != "true" ]]; then
            app_write_state "$state_file" "$source_path" "$version" "$dest_bundle" "$bundle_id" "$auto_updates"
          fi
          return 0
        fi

        if [[ -f "$state_file" && -d "$dest_bundle" ]]; then
          local prev_source prev_version prev_dest prev_auto
          prev_source="$(app_read_state_field "$state_file" source)"
          prev_version="$(app_read_state_field "$state_file" version)"
          prev_dest="$(app_read_state_field "$state_file" dest)"
          prev_auto="$(app_read_state_field "$state_file" auto_updates)"
          if [[ "$prev_source" == "$source_path" && "$prev_version" == "$version" && "$prev_dest" == "$dest_bundle" && "$prev_auto" == "$auto_updates" ]]; then
            app_persist_uninstall "$uninstall_file" "$uninstall"
            return 0
          fi
        fi

        if [[ "$verify_sig" == "true" ]] && command -v codesign >/dev/null 2>&1; then
          if codesign -d "$src_bundle" >/dev/null 2>&1; then
            if ! codesign --verify --strict "$src_bundle"; then
              echo >&2 "application-installers: invalid code signature for $name: $src_bundle"
              return 1
            fi
          fi
        fi

        echo "application-installers: installing $name ($version) to $dest_bundle" >&2
        mkdir -p "$dest_dir"

        local staging="''${dest_dir%/}/.nix-darwin-staging.''${state_name}.$$"
        local backup="''${dest_dir%/}/.nix-darwin-backup.''${state_name}.$$"
        if [[ -e "$staging" || -L "$staging" ]]; then chmod -R u+w "$staging" 2>/dev/null || true; rm -rf "$staging"; fi
        if [[ -e "$backup" || -L "$backup" ]]; then chmod -R u+w "$backup" 2>/dev/null || true; rm -rf "$backup"; fi

        if ! app_copy_bundle "$src_bundle" "$staging"; then
          chmod -R u+w "$staging" 2>/dev/null || true
          rm -rf "$staging"
          echo >&2 "application-installers: failed to copy $name"
          return 1
        fi

        if [[ "$auto_updates" == "true" ]]; then
          if ! chmod -R u+w "$staging"; then
            chmod -R u+w "$staging" 2>/dev/null || true
            rm -rf "$staging"
            echo >&2 "application-installers: failed to make $name writable"
            return 1
          fi
        fi
        if [[ -n "$owner" && "$(id -u)" -eq 0 ]]; then
          if ! chown -R "$owner" "$staging"; then
            chmod -R u+w "$staging" 2>/dev/null || true
            rm -rf "$staging"
            echo >&2 "application-installers: failed to set owner '$owner' on $name"
            return 1
          fi
        fi

        if [[ -e "$dest_bundle" || -L "$dest_bundle" ]]; then
          if ! mv "$dest_bundle" "$backup"; then
            chmod -R u+w "$staging" 2>/dev/null || true
            rm -rf "$staging"
            echo >&2 "application-installers: failed to back up existing $dest_bundle"
            echo >&2 "application-installers: replacing a notarized app may require App Management permission (System Settings > Privacy & Security > App Management)"
            return 1
          fi
        fi

        if ! mv "$staging" "$dest_bundle"; then
          if [[ -e "$backup" || -L "$backup" ]]; then
            mv "$backup" "$dest_bundle" || true
          fi
          chmod -R u+w "$staging" 2>/dev/null || true
          rm -rf "$staging"
          echo >&2 "application-installers: failed to move $name into $dest_bundle"
          return 1
        fi
        if [[ -e "$backup" || -L "$backup" ]]; then
          chmod -R u+w "$backup" 2>/dev/null || true
          rm -rf "$backup"
        fi

        app_register_ls "$dest_bundle"
        app_persist_uninstall "$uninstall_file" "$uninstall"

        # Record the new location before touching the old one, so a failed
        # removal cannot make the next activation treat the new copy as
        # unmanaged.
        local moved_from moved_version moved_auto
        moved_from="$(app_read_state_field "$state_file" dest)"
        moved_version="$(app_read_state_field "$state_file" version)"
        moved_auto="$(app_read_state_field "$state_file" auto_updates)"
        app_write_state "$state_file" "$source_path" "$version" "$dest_bundle" "$bundle_id" "$auto_updates"

        # The entry moved: remove the copy it installed at the old destination
        # so the bundle does not exist twice.
        if [[ -n "$moved_from" && "$moved_from" != "$dest_bundle" ]] && [[ -e "$moved_from" || -L "$moved_from" ]]; then
          if app_is_drifted_auto_update "$moved_from" "$moved_version" "$moved_auto"; then
            echo >&2 "application-installers: note: keeping drifted autoUpdates bundle $moved_from after $name moved to $dest_bundle"
          else
            echo >&2 "application-installers: removing previous copy of $name at $moved_from"
            app_remove_bundle "$moved_from"
          fi
        fi

        if [[ -n "$approval" ]]; then
          echo >&2 "application-installers: note: $name may require manual approval: $approval"
        fi
      }

      # Succeeds when an autoUpdates bundle's installed version differs from the
      # recorded one, i.e. the vendor updater has replaced what nix-darwin put
      # there and deleting it would lose those updates.
      app_is_drifted_auto_update() {
        local bundle="$1" recorded_version="$2" recorded_auto="$3" installed_version
        [[ "$recorded_auto" == "true" && -f "$bundle/Contents/Info.plist" && -n "$recorded_version" ]] || return 1
        installed_version="$(app_read_plist_key "$bundle/Contents/Info.plist" CFBundleShortVersionString)"
        [[ -n "$installed_version" && "$installed_version" != "$recorded_version" ]]
      }

      app_remove_bundle() {
        local bundle="$1"
        if [[ "$bundle" == /*.app && "$bundle" != "/.app" && "$bundle" != *"/../"* && "$bundle" != *"/.." ]]; then
          chmod -R u+w "$bundle" 2>/dev/null || true
          rm -rf "$bundle"
        else
          echo >&2 "application-installers: refusing to remove unsafe destination path: $bundle"
          return 1
        fi
      }

      cleanup_application_installers() {
        local state_file state_name desired_name desired uninstall_file
        local recorded_dest recorded_version recorded_auto
        for state_file in "$app_installers_state_dir"/*.state; do
          [[ -e "$state_file" ]] || continue
          state_name="''${state_file##*/}"
          state_name="''${state_name%.state}"
          desired=0
          for desired_name in "''${app_desired_state_names[@]+"''${app_desired_state_names[@]}"}"; do
            if [[ "$state_name" == "$desired_name" ]]; then
              desired=1
              break
            fi
          done
          if (( desired )); then
            continue
          fi
          echo "application-installers: removing $state_name" >&2
          uninstall_file="$app_installers_state_dir/$state_name.uninstall"
          recorded_dest="$(app_read_state_field "$state_file" dest)"
          recorded_version="$(app_read_state_field "$state_file" version)"
          recorded_auto="$(app_read_state_field "$state_file" auto_updates)"
          if [[ -n "$recorded_dest" && -d "$recorded_dest" ]] && app_is_drifted_auto_update "$recorded_dest" "$recorded_version" "$recorded_auto"; then
            echo >&2 "application-installers: note: keeping drifted autoUpdates bundle $recorded_dest (recorded $recorded_version)"
            rm -f "$state_file" "$uninstall_file"
            continue
          fi
          if [[ -f "$uninstall_file" ]]; then
            if ! APPLICATION_INSTALLER_NAME="$state_name" "$BASH" -e -o pipefail "$uninstall_file"; then
              echo >&2 "application-installers: failed to uninstall $state_name"
              return 1
            fi
          fi
          if [[ -n "$recorded_dest" && ( -d "$recorded_dest" || -L "$recorded_dest" ) ]]; then
            app_remove_bundle "$recorded_dest"
          fi
          rm -f "$state_file" "$uninstall_file"
        done
      }

      if [[ "$app_cleanup_enabled" == "true" ]]; then
        cleanup_application_installers
      fi

      ${concatStringsSep "\n" (map renderInvocation apps)}
    '';
  };
}
