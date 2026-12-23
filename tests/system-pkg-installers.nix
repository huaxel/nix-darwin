{
  config,
  lib,
  pkgs,
  ...
}:

let
  fakePackage = pkgs.runCommand "fake-pkg-installer" { } ''
    mkdir -p $out
    touch $out/Fake.pkg
  '';

  fakeBundlePackage = pkgs.runCommand "fake-bundle-2.0.0" { } ''
    mkdir -p $out/FakeBundle.pkg/Contents
    touch $out/FakeBundle.pkg/Contents/Info.plist
  '';

  fakeTools = pkgs.runCommand "fake-pkg-tools" { } ''
    mkdir -p $out/bin
    cat > $out/bin/installer <<'SCRIPT'
    #!/usr/bin/env bash
    set -euo pipefail
    printf 'installer %s\n' "$*" >> "$FAKE_LOG"
    if [ "''${FAKE_FAIL:-0}" = 1 ]; then
      exit 1
    fi
    for id in $FAKE_RECEIPTS; do
      touch "$FAKE_RECEIPT_DIR/$id"
    done
    SCRIPT
    chmod +x $out/bin/installer

    cat > $out/bin/pkgutil <<'SCRIPT'
    #!/usr/bin/env bash
    if [ "''${1:-}" = "--pkg-info" ] && [ -n "''${2:-}" ]; then
      test -e "$FAKE_RECEIPT_DIR/$2"
      exit $?
    fi
    exit 1
    SCRIPT
    chmod +x $out/bin/pkgutil
  '';

  activationScript = pkgs.writeText "pkg-installers-activation" config.system.activationScripts.pkgInstallers.text;
in
{
  system.pkgInstallersCleanup = true;

  system.pkgInstallers = {
    demo = {
      package = fakePackage;
      pkg = "${fakePackage}/Fake.pkg";
      receipts = [
        "com.example.demo"
        "com.example.demo-helper"
      ];
      version = "1.2.3";
      # A literal local path must be copied to the store, not referenced in place.
      choiceChanges = ./fixtures/system-pkg-installers/choices.xml;
      requiresReboot = true;
      requiresApproval = "Approve the system extension in System Settings";
      preInstall = "echo pre-install demo hook >&2";
      postInstall = "echo post-install demo hook >&2";
      uninstall = "echo uninstall demo hook >&2";
    };

    simple = {
      package = fakePackage;
      pkg = "${fakePackage}/Fake.pkg";
      receipts = [ "com.example.simple" ];
      version = "0.1";
    };

    bundle = {
      package = fakeBundlePackage;
      pkg = "${fakeBundlePackage}/FakeBundle.pkg";
      receipts = [ "com.example.bundle" ];
    };
  };

  test = ''
    echo "checking pkg installer activation script" >&2
    bash -n ${config.out}/activate

    grep 'pkg-installers: installing' ${config.out}/activate
    grep 'pkg-installers: package file' ${config.out}/activate
    grep 'pkg-installers: failed to install' ${config.out}/activate
    grep 'did not register receipt' ${config.out}/activate
    grep 'pkg-installers: note: .*reboot' ${config.out}/activate
    grep 'pkg-installers: note: .*manual approval' ${config.out}/activate
    grep 'installer -pkg' ${config.out}/activate
    grep 'applyChoiceChangesXML' ${config.out}/activate
    grep -E '/nix/store/[a-z0-9]{32}-choices\.xml' ${config.out}/activate
    ! grep -F 'fixtures/system-pkg-installers/choices.xml' ${config.out}/activate

    grep 'com.example.demo' ${config.out}/activate
    grep 'com.example.demo-helper' ${config.out}/activate
    grep 'com.example.simple' ${config.out}/activate
    grep '1.2.3' ${config.out}/activate

    grep 'pre-install demo hook' ${config.out}/activate
    grep 'post-install demo hook' ${config.out}/activate
    grep 'uninstall demo hook' ${config.out}/activate
    grep 'PKG_INSTALLER_NAME' ${config.out}/activate

    grep 'PKG_INSTALLERS_STATE_DIR' ${config.out}/activate
    grep 'state_value="\$pkg_path|\$version|\$choices"' ${config.out}/activate
    grep 'cleanup_enabled=true' ${config.out}/activate
    grep 'cleanup_pkg_installers' ${config.out}/activate

    echo "checking pkg installer behavior with fake tools" >&2
    export FAKE_LOG="$TMPDIR/installer.log"
    export FAKE_RECEIPT_DIR="$TMPDIR/receipts"
    export FAKE_RECEIPTS="com.example.demo com.example.demo-helper com.example.simple com.example.bundle"
    export PATH=${fakeTools}/bin:$PATH
    export PKG_INSTALLERS_STATE_DIR="$TMPDIR/state"
    mkdir -p "$FAKE_RECEIPT_DIR" "$PKG_INSTALLERS_STATE_DIR"
    : > "$FAKE_LOG"
    printf 'old|0|\n' > "$PKG_INSTALLERS_STATE_DIR/obsolete.state"
    cat > "$PKG_INSTALLERS_STATE_DIR/obsolete.uninstall" <<'EOF'
    echo "obsolete-uninstall $PKG_INSTALLER_NAME" >> "$FAKE_LOG"
    EOF

    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/first.err"
    test "$(grep -c '^installer ' "$FAKE_LOG")" -eq 3
    grep -q -- '-applyChoiceChangesXML' "$FAKE_LOG"
    grep -q 'pre-install demo hook' "$TMPDIR/first.err"
    grep -q 'post-install demo hook' "$TMPDIR/first.err"
    grep -q 'require a reboot' "$TMPDIR/first.err"
    grep -q 'manual approval' "$TMPDIR/first.err"
    test -f "$PKG_INSTALLERS_STATE_DIR/demo.state"
    test -f "$PKG_INSTALLERS_STATE_DIR/simple.state"
    test -f "$PKG_INSTALLERS_STATE_DIR/bundle.state"
    grep -q '|2\.0\.0|$' "$PKG_INSTALLERS_STATE_DIR/bundle.state"
    test "$(stat -c '%a' "$PKG_INSTALLERS_STATE_DIR")" = "700"
    test "$(stat -c '%a' "$PKG_INSTALLERS_STATE_DIR/demo.state")" = "600"
    test "$(stat -c '%a' "$PKG_INSTALLERS_STATE_DIR/demo.uninstall")" = "600"
    grep -q 'uninstall demo hook' "$PKG_INSTALLERS_STATE_DIR/demo.uninstall"
    test ! -e "$PKG_INSTALLERS_STATE_DIR/simple.uninstall"
    grep -q '^obsolete-uninstall obsolete$' "$FAKE_LOG"
    obsolete_line=$(grep -n '^obsolete-uninstall obsolete$' "$FAKE_LOG" | cut -d: -f1)
    first_install_line=$(grep -n '^installer ' "$FAKE_LOG" | head -1 | cut -d: -f1)
    test "$obsolete_line" -lt "$first_install_line"
    grep -q 'pkg-installers: removing obsolete' "$TMPDIR/first.err"
    test ! -e "$PKG_INSTALLERS_STATE_DIR/obsolete.state"
    test ! -e "$PKG_INSTALLERS_STATE_DIR/obsolete.uninstall"

    echo "checking pkg installer skips unchanged payloads" >&2
    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/second.err"
    test "$(grep -c '^installer ' "$FAKE_LOG")" -eq 3
    test ! -s "$TMPDIR/second.err"

    echo "checking pkg installer repairs a missing receipt" >&2
    rm "$FAKE_RECEIPT_DIR/com.example.demo-helper"
    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/third.err"
    test "$(grep -c '^installer ' "$FAKE_LOG")" -eq 4
    test -e "$FAKE_RECEIPT_DIR/com.example.demo-helper"

    echo "checking cleanup failure keeps state for retry" >&2
    printf 'broken|0|\n' > "$PKG_INSTALLERS_STATE_DIR/broken.state"
    cat > "$PKG_INSTALLERS_STATE_DIR/broken.uninstall" <<'EOF'
    false
    echo "should-not-run" >> "$FAKE_LOG"
    EOF
    if ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/cleanup-fail.err"; then
      echo "expected cleanup failure to fail activation" >&2
      exit 1
    fi
    test -f "$PKG_INSTALLERS_STATE_DIR/broken.state"
    test -f "$PKG_INSTALLERS_STATE_DIR/broken.uninstall"
    ! grep -q 'should-not-run' "$FAKE_LOG"
    grep -q 'failed to uninstall broken' "$TMPDIR/cleanup-fail.err"
    rm -f "$PKG_INSTALLERS_STATE_DIR/broken.state" "$PKG_INSTALLERS_STATE_DIR/broken.uninstall"

    echo "checking pkg installer failure does not write state or uninstall" >&2
    rm -rf "$PKG_INSTALLERS_STATE_DIR" "$FAKE_RECEIPT_DIR"/*
    if FAKE_FAIL=1 ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/fail.err"; then
      echo "expected installer failure to fail activation" >&2
      exit 1
    fi
    test ! -f "$PKG_INSTALLERS_STATE_DIR/bundle.state"
    test ! -f "$PKG_INSTALLERS_STATE_DIR/demo.state"
    test ! -f "$PKG_INSTALLERS_STATE_DIR/demo.uninstall"
    grep -q 'failed to install bundle' "$TMPDIR/fail.err"
  '';
}
