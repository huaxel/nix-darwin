{
  config,
  pkgs,
  ...
}:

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
  '';
}
