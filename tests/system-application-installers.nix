{
  config,
  lib,
  pkgs,
  ...
}:

let
  mkFakeApp =
    {
      name,
      bundleName,
      bundleId,
      version,
      signed ? true,
    }:
    pkgs.runCommand "${name}-${version}" { } ''
      mkdir -p "$out/${bundleName}/Contents/MacOS"
      cat > "$out/${bundleName}/Contents/Info.plist" <<'EOF'
      CFBundleIdentifier=${bundleId}
      CFBundleShortVersionString=${version}
      EOF
      printf '#!/bin/sh\necho %s\n' "${version}" > "$out/${bundleName}/Contents/MacOS/run"
      chmod +x "$out/${bundleName}/Contents/MacOS/run"
      ${lib.optionalString signed ''
        touch "$out/${bundleName}/Contents/_CodeSignature"
      ''}
    '';

  managedApp = mkFakeApp {
    name = "managed-app";
    bundleName = "Managed.app";
    bundleId = "com.example.managed";
    version = "1.2.3";
  };

  sparkleApp = mkFakeApp {
    name = "sparkle-app";
    bundleName = "Sparkle.app";
    bundleId = "com.example.sparkle";
    version = "2.0.0";
  };

  adoptedApp = mkFakeApp {
    name = "adopted-app";
    bundleName = "Adopted.app";
    bundleId = "com.example.adopted";
    version = "3.0.0";
  };

  fakeTools = pkgs.runCommand "fake-app-tools" { } ''
    mkdir -p $out/bin

    cat > $out/bin/PlistBuddy <<'SCRIPT'
    #!/usr/bin/env bash
    set -euo pipefail
    # Expected: PlistBuddy -c "Print :KEY" /path/to/Info.plist
    cmd="$2"
    plist="$3"
    key="''${cmd#Print :}"
    grep -m1 "^''${key}=" "$plist" | cut -d= -f2-
    SCRIPT
    chmod +x $out/bin/PlistBuddy

    cat > $out/bin/codesign <<'SCRIPT'
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ "$1" == "-d" ]]; then
      test -e "$2/Contents/_CodeSignature"
      exit $?
    fi
    if [[ "$1" == "--verify" ]]; then
      if [[ "''${FAKE_BAD_SIG:-0}" == "1" ]]; then
        exit 1
      fi
      exit 0
    fi
    exit 1
    SCRIPT
    chmod +x $out/bin/codesign

    cat > $out/bin/lsregister <<'SCRIPT'
    #!/usr/bin/env bash
    set -euo pipefail
    printf 'lsregister %s\n' "$*" >> "$FAKE_LOG"
    SCRIPT
    chmod +x $out/bin/lsregister

    cat > $out/bin/ditto <<'SCRIPT'
    #!/usr/bin/env bash
    set -euo pipefail
    printf 'ditto %s %s\n' "$1" "$2" >> "$FAKE_LOG"
    cp -R "$1" "$2"
    SCRIPT
    chmod +x $out/bin/ditto
  '';

  activationScript = pkgs.writeText "application-installers-activation" config.system.activationScripts.applicationInstallers.text;

in
{
  system.applicationInstallersCleanup = true;

  system.applicationInstallers = {
    managed = {
      source = managedApp;
      bundle = "Managed.app";
      requiresApproval = "Grant Accessibility in System Settings";
      uninstall = "echo uninstall managed hook >&2";
    };

    sparkle = {
      source = sparkleApp;
      bundle = "Sparkle.app";
      autoUpdates = true;
    };

    adopted = {
      source = adoptedApp;
      bundle = "Adopted.app";
      adoptExisting = true;
    };
  };

  test = ''
    echo "checking application installer activation script" >&2
    bash -n ${config.out}/activate

    grep 'application-installers: installing' ${config.out}/activate
    grep 'application-installers: note: .*drifted' ${config.out}/activate
    grep 'application-installers: invalid code signature' ${config.out}/activate
    grep 'application-installers: duplicate CFBundleIdentifier' ${config.out}/activate
    grep 'cleanup_application_installers' ${config.out}/activate
    grep 'APPLICATION_INSTALLERS_STATE_DIR' ${config.out}/activate

    echo "checking application installer behavior with fake tools" >&2
    export FAKE_LOG="$TMPDIR/app.log"
    export PATH=${fakeTools}/bin:$PATH
    export APPLICATION_INSTALLERS_STATE_DIR="$TMPDIR/state"
    export APPLICATION_INSTALLERS_DEST_DIR="$TMPDIR/Applications"
    mkdir -p "$APPLICATION_INSTALLERS_STATE_DIR" "$APPLICATION_INSTALLERS_DEST_DIR"
    : > "$FAKE_LOG"

    # Seed two obsolete entries: one normal (should be deleted), one drifted autoUpdates (should be kept, uninstall NOT run).
    mkdir -p "$APPLICATION_INSTALLERS_DEST_DIR/Obsolete.app/Contents"
    cat > "$APPLICATION_INSTALLERS_DEST_DIR/Obsolete.app/Contents/Info.plist" <<'EOF'
    CFBundleIdentifier=com.example.obsolete
    CFBundleShortVersionString=1.0.0
    EOF
    cat > "$APPLICATION_INSTALLERS_STATE_DIR/obsolete.state" <<EOF
    source=/nix/store/fake-obsolete
    version=1.0.0
    dest=$APPLICATION_INSTALLERS_DEST_DIR/Obsolete.app
    bundle_id=com.example.obsolete
    auto_updates=false
    EOF
    cat > "$APPLICATION_INSTALLERS_STATE_DIR/obsolete.uninstall" <<'EOF'
    echo "obsolete-uninstall $APPLICATION_INSTALLER_NAME" >> "$FAKE_LOG"
    EOF

    mkdir -p "$APPLICATION_INSTALLERS_DEST_DIR/Drifted.app/Contents"
    cat > "$APPLICATION_INSTALLERS_DEST_DIR/Drifted.app/Contents/Info.plist" <<'EOF'
    CFBundleIdentifier=com.example.drifted
    CFBundleShortVersionString=9.9.9
    EOF
    cat > "$APPLICATION_INSTALLERS_STATE_DIR/drifted.state" <<EOF
    source=/nix/store/fake-drifted
    version=1.0.0
    dest=$APPLICATION_INSTALLERS_DEST_DIR/Drifted.app
    bundle_id=com.example.drifted
    auto_updates=true
    EOF
    cat > "$APPLICATION_INSTALLERS_STATE_DIR/drifted.uninstall" <<'EOF'
    echo "drifted-uninstall-should-not-run" >> "$FAKE_LOG"
    EOF

    # A manually installed copy that `adoptExisting` allows nix-darwin to take over.
    mkdir -p "$APPLICATION_INSTALLERS_DEST_DIR/Adopted.app/Contents"
    echo manual-copy > "$APPLICATION_INSTALLERS_DEST_DIR/Adopted.app/Contents/USER_FILE"

    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/first.err"
    test "$(grep -c '^ditto ' "$FAKE_LOG")" -eq 3
    test "$(grep -c '^lsregister ' "$FAKE_LOG")" -eq 3
    test ! -e "$APPLICATION_INSTALLERS_DEST_DIR/Adopted.app/Contents/USER_FILE"
    grep -q '^version=3\.0\.0$' "$APPLICATION_INSTALLERS_STATE_DIR/adopted.state"
    test -d "$APPLICATION_INSTALLERS_DEST_DIR/Managed.app"
    test -d "$APPLICATION_INSTALLERS_DEST_DIR/Sparkle.app"
    test -f "$APPLICATION_INSTALLERS_STATE_DIR/managed.state"
    test -f "$APPLICATION_INSTALLERS_STATE_DIR/sparkle.state"
    grep -q '^version=1\.2\.3$' "$APPLICATION_INSTALLERS_STATE_DIR/managed.state"
    grep -q '^bundle_id=com\.example\.managed$' "$APPLICATION_INSTALLERS_STATE_DIR/managed.state"
    grep -q 'manual approval: Grant Accessibility' "$TMPDIR/first.err"
    test "$(stat -c '%a' "$APPLICATION_INSTALLERS_STATE_DIR")" = "700"
    test "$(stat -c '%a' "$APPLICATION_INSTALLERS_STATE_DIR/managed.state")" = "600"
    test "$(stat -c '%a' "$APPLICATION_INSTALLERS_STATE_DIR/managed.uninstall")" = "600"

    # Obsolete normal app removed; drifted autoUpdates app preserved and uninstall skipped.
    grep -q '^obsolete-uninstall obsolete$' "$FAKE_LOG"
    ! grep -q 'drifted-uninstall-should-not-run' "$FAKE_LOG"
    test ! -e "$APPLICATION_INSTALLERS_DEST_DIR/Obsolete.app"
    test ! -e "$APPLICATION_INSTALLERS_STATE_DIR/obsolete.state"
    test -d "$APPLICATION_INSTALLERS_DEST_DIR/Drifted.app"
    test ! -e "$APPLICATION_INSTALLERS_STATE_DIR/drifted.state"
    test ! -e "$APPLICATION_INSTALLERS_STATE_DIR/drifted.uninstall"
    grep -q 'keeping drifted autoUpdates bundle' "$TMPDIR/first.err"

    echo "checking unchanged apps are skipped" >&2
    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/second.err"
    test "$(grep -c '^ditto ' "$FAKE_LOG")" -eq 3
    test ! -s "$TMPDIR/second.err"

    echo "checking autoUpdates preserves vendor-updated bundle and reports drift" >&2
    cat > "$APPLICATION_INSTALLERS_DEST_DIR/Sparkle.app/Contents/Info.plist" <<'EOF'
    CFBundleIdentifier=com.example.sparkle
    CFBundleShortVersionString=2.5.0
    EOF
    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/drift.err"
    test "$(grep -c '^ditto ' "$FAKE_LOG")" -eq 3
    grep -q 'sparkle drifted (installed 2.5.0, pinned 2.0.0)' "$TMPDIR/drift.err"
    grep -q 'CFBundleShortVersionString=2.5.0' "$APPLICATION_INSTALLERS_DEST_DIR/Sparkle.app/Contents/Info.plist"

    echo "checking removing autoUpdates bundle allows clean reinstall" >&2
    rm -rf "$APPLICATION_INSTALLERS_DEST_DIR/Sparkle.app"
    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/reinstall.err"
    grep -q 'CFBundleShortVersionString=2.0.0' "$APPLICATION_INSTALLERS_DEST_DIR/Sparkle.app/Contents/Info.plist"

    echo "checking invalid code signature fails without writing state or uninstall" >&2
    chmod -R u+w "$APPLICATION_INSTALLERS_DEST_DIR" 2>/dev/null || true
    rm -rf "$APPLICATION_INSTALLERS_STATE_DIR"/* "$APPLICATION_INSTALLERS_DEST_DIR"/*
    if FAKE_BAD_SIG=1 ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/badsig.err"; then
      echo "expected invalid signature to fail activation" >&2
      exit 1
    fi
    grep -q 'invalid code signature' "$TMPDIR/badsig.err"
    test ! -e "$APPLICATION_INSTALLERS_STATE_DIR/managed.state"
    test ! -e "$APPLICATION_INSTALLERS_STATE_DIR/managed.uninstall"
    test ! -e "$APPLICATION_INSTALLERS_DEST_DIR/Managed.app"

    echo "checking an unmanaged pre-existing bundle is never replaced" >&2
    chmod -R u+w "$APPLICATION_INSTALLERS_DEST_DIR" 2>/dev/null || true
    rm -rf "$APPLICATION_INSTALLERS_STATE_DIR"/* "$APPLICATION_INSTALLERS_DEST_DIR"/*
    mkdir -p "$APPLICATION_INSTALLERS_DEST_DIR/Managed.app/Contents"
    echo user-data > "$APPLICATION_INSTALLERS_DEST_DIR/Managed.app/Contents/USER_FILE"
    if ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/unmanaged.err"; then
      echo "expected unmanaged bundle to fail activation" >&2
      exit 1
    fi
    grep -q 'refusing to replace .*Managed.app' "$TMPDIR/unmanaged.err"
    grep -q 'adoptExisting = true' "$TMPDIR/unmanaged.err"
    test -e "$APPLICATION_INSTALLERS_DEST_DIR/Managed.app/Contents/USER_FILE"
    test ! -e "$APPLICATION_INSTALLERS_STATE_DIR/managed.state"

    echo "checking a changed destination removes the previous copy" >&2
    chmod -R u+w "$APPLICATION_INSTALLERS_DEST_DIR" 2>/dev/null || true
    rm -rf "$APPLICATION_INSTALLERS_STATE_DIR"/* "$APPLICATION_INSTALLERS_DEST_DIR"
    old_dir="$TMPDIR/OldApplications" new_dir="$TMPDIR/NewApplications"
    APPLICATION_INSTALLERS_DEST_DIR="$old_dir" ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/move-1.err"
    test -d "$old_dir/Managed.app" && test -d "$old_dir/Sparkle.app" && test -d "$old_dir/Adopted.app"
    # The vendor updater has replaced Sparkle at the old location.
    chmod -R u+w "$old_dir/Sparkle.app"
    sed -i 's/^CFBundleShortVersionString=.*/CFBundleShortVersionString=2.5.0/' "$old_dir/Sparkle.app/Contents/Info.plist"

    APPLICATION_INSTALLERS_DEST_DIR="$new_dir" ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/move-2.err"
    cat "$TMPDIR/move-2.err" >&2
    test -d "$new_dir/Managed.app" && test -d "$new_dir/Sparkle.app" && test -d "$new_dir/Adopted.app"
    test ! -e "$old_dir/Managed.app"
    test ! -e "$old_dir/Adopted.app"
    grep -q "removing previous copy of managed at $old_dir/Managed.app" "$TMPDIR/move-2.err"
    test -d "$old_dir/Sparkle.app"
    grep -q "keeping drifted autoUpdates bundle $old_dir/Sparkle.app" "$TMPDIR/move-2.err"
    grep -qx "dest=$new_dir/Managed.app" "$APPLICATION_INSTALLERS_STATE_DIR/managed.state"
    grep -qx "dest=$new_dir/Sparkle.app" "$APPLICATION_INSTALLERS_STATE_DIR/sparkle.state"

    echo "checking a moved entry is then stable" >&2
    APPLICATION_INSTALLERS_DEST_DIR="$new_dir" ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/move-3.err"
    test ! -s "$TMPDIR/move-3.err"
  '';
}
