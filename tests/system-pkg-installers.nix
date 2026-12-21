{ config, pkgs, ... }:

let
  fakePackage = pkgs.runCommand "fake-pkg-installer" { } ''
    mkdir -p $out
    touch $out/Fake.pkg
  '';

  fakeChoices = pkgs.writeText "fake-choices.xml" "<choices/>";
in
{
  system.pkgInstallers = {
    demo = {
      package = fakePackage;
      pkg = "${fakePackage}/Fake.pkg";
      receipts = [
        "com.example.demo"
        "com.example.demo-helper"
      ];
      version = "1.2.3";
      choiceChanges = fakeChoices;
      requiresReboot = true;
      requiresApproval = "Approve the system extension in System Settings";
      preInstall = "echo pre-install demo hook >&2";
      postInstall = "echo post-install demo hook >&2";
    };

    simple = {
      package = fakePackage;
      receipts = [ "com.example.simple" ];
      version = "0.1";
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
    grep '/usr/sbin/installer -pkg' ${config.out}/activate
    grep 'applyChoiceChangesXML' ${config.out}/activate

    grep 'com.example.demo' ${config.out}/activate
    grep 'com.example.demo-helper' ${config.out}/activate
    grep 'com.example.simple' ${config.out}/activate
    grep '1.2.3' ${config.out}/activate

    grep 'pre-install demo hook' ${config.out}/activate
    grep 'post-install demo hook' ${config.out}/activate
    grep 'PKG_INSTALLER_NAME' ${config.out}/activate

    grep 'pkg_installers_state_dir=/var/db/nix-darwin/pkg-installers' ${config.out}/activate
    grep 'state_value="\$pkg_path|\$version"' ${config.out}/activate
  '';
}
