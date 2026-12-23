{
  config,
  pkgs,
  ...
}:

let
  activationScript = pkgs.writeText "file-flags-activation" config.system.activationScripts.fileFlags.text;
in
{
  system.fileFlags = {
    "/Volumes" = "nohidden";
    "/Users/example/Library" = "hidden";
    "/does/not/exist" = "hidden";
  };

  test = ''
    echo "checking file flags activation" >&2
    grep -F '/usr/bin/chflags' ${config.out}/activate
    grep -F 'nohidden' ${config.out}/activate
    grep -F '/Users/example/Library' ${config.out}/activate

    echo "checking flags are applied to existing paths and missing paths are skipped" >&2
    export FILE_FLAGS_ROOT="$TMPDIR/root"
    mkdir -p "$FILE_FLAGS_ROOT/Volumes" "$FILE_FLAGS_ROOT/Users/example/Library"
    /usr/bin/chflags hidden "$FILE_FLAGS_ROOT/Volumes"

    ${pkgs.bash}/bin/bash -e -o pipefail ${activationScript} 2> "$TMPDIR/activate.err"
    cat "$TMPDIR/activate.err" >&2

    /bin/ls -ldO "$FILE_FLAGS_ROOT/Volumes" "$FILE_FLAGS_ROOT/Users/example/Library" >&2
    ! /bin/ls -ldO "$FILE_FLAGS_ROOT/Volumes" | grep -q hidden
    /bin/ls -ldO "$FILE_FLAGS_ROOT/Users/example/Library" | grep -q hidden
    ! grep -q '/does/not/exist' "$TMPDIR/activate.err"
    test ! -e "$FILE_FLAGS_ROOT/does"

    # Clear flags so the sandbox can clean up.
    /usr/bin/chflags -R 0 "$FILE_FLAGS_ROOT"
  '';
}
