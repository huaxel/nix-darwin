{
  config,
  pkgs,
  ...
}:

let
  # Stand-ins that run the wrapped command as-is and log `defaults` calls, so
  # the generated activation fragments can be executed in the build sandbox.
  fakeTools = pkgs.runCommand "fake-defaults-tools" { } ''
    mkdir -p $out/bin
    cat > $out/bin/launchctl <<'SCRIPT'
    #!/usr/bin/env bash
    # launchctl asuser UID cmd...
    shift 2
    exec "$@"
    SCRIPT
    cat > $out/bin/sudo <<'SCRIPT'
    #!/usr/bin/env bash
    while [ "$1" != "--" ]; do shift; done
    shift
    exec "$@"
    SCRIPT
    cat > $out/bin/id <<'SCRIPT'
    #!/usr/bin/env bash
    echo 501
    SCRIPT
    cat > $out/bin/defaults <<'SCRIPT'
    #!/usr/bin/env bash
    printf '%s %s %s\n' "$1" "$2" "$3" >> "$FAKE_LOG"
    # Behave like a missing key: `defaults delete` fails loudly.
    if [ "$1" = delete ]; then
      echo "Domain $2 does not exist" >&2
      exit 1
    fi
    SCRIPT
    chmod +x $out/bin/*
  '';

  systemScript = pkgs.writeText "defaults-activation" config.system.activationScripts.defaults.text;
  userScript = pkgs.writeText "user-defaults-activation" config.system.activationScripts.userDefaults.text;
in
{
  system.primaryUser = "test-defaults-user";

  system.defaults.deleteSystemPreferences = {
    "/Library/Preferences/com.apple.SoftwareUpdate" = [ "AutomaticCheckEnabled" ];
  };

  system.defaults.deleteUserPreferences = {
    "com.apple.LaunchServices" = [
      "LSQuarantine"
      "LSHandlers"
    ];
  };

  # A write after a delete in the same domain must win.
  system.defaults.CustomSystemPreferences = {
    "/Library/Preferences/com.apple.SoftwareUpdate" = {
      AutomaticCheckEnabled = true;
    };
  };

  system.defaults.CustomUserPreferences = {
    "com.apple.LaunchServices" = {
      LSQuarantine = true;
    };
  };

  test = ''
    echo "checking system defaults deletion" >&2
    grep -F 'defaults delete /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled' ${config.out}/activate

    echo "checking user defaults deletion uses primary user" >&2
    grep -F 'launchctl asuser "$(id -u -- test-defaults-user)" sudo --user=test-defaults-user -- defaults delete com.apple.LaunchServices LSQuarantine' ${config.out}/activate
    grep -F 'launchctl asuser "$(id -u -- test-defaults-user)" sudo --user=test-defaults-user -- defaults delete com.apple.LaunchServices LSHandlers' ${config.out}/activate

    echo "checking defaults deletion is non-fatal" >&2
    grep -F '2>/dev/null || true' ${config.out}/activate

    echo "checking system defaults deletion runs before writes" >&2
    delete_line=$(grep -nF 'defaults delete /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled' ${config.out}/activate | head -1 | cut -d: -f1)
    write_line=$(grep -nF 'defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled' ${config.out}/activate | head -1 | cut -d: -f1)
    test -n "$delete_line"
    test -n "$write_line"
    test "$delete_line" -lt "$write_line"

    echo "checking user defaults deletion runs before writes" >&2
    delete_line=$(grep -nF 'defaults delete com.apple.LaunchServices LSQuarantine' ${config.out}/activate | head -1 | cut -d: -f1)
    write_line=$(grep -nF 'defaults write com.apple.LaunchServices LSQuarantine' ${config.out}/activate | head -1 | cut -d: -f1)
    test -n "$delete_line"
    test -n "$write_line"
    test "$delete_line" -lt "$write_line"

    echo "checking generated fragments run and tolerate missing keys" >&2
    export FAKE_LOG="$TMPDIR/defaults.log"
    : > "$FAKE_LOG"
    PATH=${fakeTools}/bin:$PATH ${pkgs.bash}/bin/bash -e -o pipefail ${systemScript} 2> "$TMPDIR/system.err"
    PATH=${fakeTools}/bin:$PATH ${pkgs.bash}/bin/bash -e -o pipefail ${userScript} 2> "$TMPDIR/user.err"
    cat "$FAKE_LOG" >&2
    # Missing-key errors are silenced.
    ! grep -q 'does not exist' "$TMPDIR/system.err" "$TMPDIR/user.err"
    grep -qx 'delete /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled' "$FAKE_LOG"
    grep -qx 'delete com.apple.LaunchServices LSHandlers' "$FAKE_LOG"
    grep -qx 'delete com.apple.LaunchServices LSQuarantine' "$FAKE_LOG"
    # Deletes run before the write of the same key.
    test "$(grep -n 'delete com.apple.LaunchServices LSQuarantine' "$FAKE_LOG" | cut -d: -f1)" \
      -lt "$(grep -n 'write com.apple.LaunchServices LSQuarantine' "$FAKE_LOG" | cut -d: -f1)"
  '';
}
