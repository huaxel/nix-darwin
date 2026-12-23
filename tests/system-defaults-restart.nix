{
  config,
  pkgs,
  ...
}:

let
  # Stand-ins so the generated user defaults fragment can run in the sandbox:
  # `defaults` keeps one file per domain, `killall` only logs.
  fakeTools = pkgs.runCommand "fake-restart-tools" { } ''
    mkdir -p $out/bin
    cat > $out/bin/launchctl <<'SCRIPT'
    #!/usr/bin/env bash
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
    set -euo pipefail
    file="$FAKE_DEFAULTS/$(printf '%s' "$2" | tr '/~' '__')"
    case "$1" in
      read)
        test -f "$file" || exit 1
        sort "$file"
        ;;
      write)
        touch "$file"
        grep -v "^$3=" "$file" > "$file.tmp" || true
        printf '%s=%s\n' "$3" "$(printf '%s' "$4" | tr -d '\n')" >> "$file.tmp"
        mv "$file.tmp" "$file"
        ;;
    esac
    SCRIPT
    cat > $out/bin/killall <<'SCRIPT'
    #!/usr/bin/env bash
    echo "killall $*" >> "$FAKE_LOG"
    SCRIPT
    cat > $out/bin/sha256 <<'SCRIPT'
    #!/usr/bin/env bash
    sha256sum | cut -d' ' -f1
    SCRIPT
    chmod +x $out/bin/*
  '';

  userScript = pkgs.writeText "user-defaults-activation" config.system.activationScripts.userDefaults.text;
in
{
  system.primaryUser = "test-restart-user";

  system.defaults.dock.autohide = true;
  system.defaults.finder.AppleShowAllFiles = true;
  system.defaults.menuExtraClock.ShowSeconds = true;
  system.defaults.controlcenter.Sound = false;

  test = ''
    echo "checking restart commands are generated" >&2
    grep -F 'killall -qu test-restart-user Dock' ${config.out}/activate
    grep -F 'killall -qu test-restart-user Finder' ${config.out}/activate
    grep -F 'killall -qu test-restart-user ControlCenter' ${config.out}/activate
    grep -F 'killall -qu test-restart-user SystemUIServer' ${config.out}/activate

    export FAKE_DEFAULTS="$TMPDIR/defaults" FAKE_LOG="$TMPDIR/killall.log"
    mkdir -p "$FAKE_DEFAULTS"
    run() {
      : > "$FAKE_LOG"
      PATH=${fakeTools}/bin:${pkgs.bash}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin \
        ${pkgs.bash}/bin/bash -e -o pipefail ${userScript} 2>/dev/null
      cat "$FAKE_LOG" >&2
    }

    echo "checking first activation restarts Finder and menu bar processes" >&2
    run
    grep -qx 'killall -qu test-restart-user Finder' "$FAKE_LOG"
    grep -qx 'killall -qu test-restart-user ControlCenter' "$FAKE_LOG"
    grep -qx 'killall -qu test-restart-user SystemUIServer' "$FAKE_LOG"

    echo "checking unchanged activation does not restart them" >&2
    run
    ! grep -q 'Finder' "$FAKE_LOG"
    ! grep -q 'ControlCenter' "$FAKE_LOG"
    ! grep -q 'SystemUIServer' "$FAKE_LOG"

    echo "checking an external change is reverted and triggers a Finder restart" >&2
    for f in "$FAKE_DEFAULTS"/com.apple.finder; do
      sed -i 's/^AppleShowAllFiles=.*/AppleShowAllFiles=changed/' "$f"
    done
    run
    grep -qx 'killall -qu test-restart-user Finder' "$FAKE_LOG"
    ! grep -q 'ControlCenter' "$FAKE_LOG"
  '';
}
