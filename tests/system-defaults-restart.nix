{
  config,
  ...
}:

{
  system.primaryUser = "test-restart-user";

  system.defaults.dock.autohide = true;
  system.defaults.finder.AppleShowAllFiles = true;
  system.defaults.menuExtraClock.ShowSeconds = true;
  system.defaults.controlcenter.Sound = false;

  test = ''
    echo "checking Dock restart" >&2
    grep -F 'killall -qu test-restart-user Dock' ${config.out}/activate

    echo "checking Finder restart is gated on changed defaults" >&2
    grep -F '_previousFinderDefaults=' ${config.out}/activate
    grep -F '_currentFinderDefaults=' ${config.out}/activate
    grep -F 'if [[ "$_previousFinderDefaults" != "$_currentFinderDefaults" ]]; then' ${config.out}/activate
    grep -F 'killall -qu test-restart-user Finder' ${config.out}/activate

    echo "checking ControlCenter restart is gated on changed defaults" >&2
    grep -F '_previousMenuExtraClockDefaults=' ${config.out}/activate
    grep -F '_currentMenuExtraClockDefaults=' ${config.out}/activate
    grep -F '_previousControlCenterDefaults=' ${config.out}/activate
    grep -F '_currentControlCenterDefaults=' ${config.out}/activate
    grep -F 'killall -qu test-restart-user ControlCenter' ${config.out}/activate
    grep -F 'killall -qu test-restart-user SystemUIServer' ${config.out}/activate
    # The restart must not run unconditionally.
    test "$(grep -c 'restarting Finder' ${config.out}/activate)" -eq 1
  '';
}
