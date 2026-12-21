{
  config,
  ...
}:

{
  system.fileFlags = {
    "/Volumes" = "nohidden";
    "/Users/example/Library" = "nohidden";
  };

  test = ''
    echo "checking file flags activation" >&2
    grep -F '/usr/bin/chflags' ${config.out}/activate
    grep -F 'nohidden /Volumes' ${config.out}/activate
    grep -F 'nohidden /Users/example/Library' ${config.out}/activate
    grep -F 'if [[ -e /Volumes ]]' ${config.out}/activate
  '';
}
