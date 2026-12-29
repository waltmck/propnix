# Hollow Knight: Silksong (GOG) via Wine. Both hosts share the same Windows game data. Since 1.1.33502
# the game uses a public Unity release with a matching ARM64 player. On aarch64 the player and Mono
# run natively without FEX (user-verified). On x86_64 the game uses the shipped player and runtime.
# See docs/research/unity-arm64-player.md for the earlier branch build and the native launch trace.
#
# The game uses the shared Wine defaults and stores the same VidVSync and VidTFR PlayerPrefs as
# Hollow Knight under its own HKCU key.
#
#   nix run '.#hollow-knight-silksong'   # both Linux hosts
{
  lib,
  mkApp,
  presets,
}:
mkApp {
  pname = "hollow-knight-silksong";
  maintainers = [ "waltmck" ];
  appid = "hollow-knight-silksong";
  name = "Hollow Knight: Silksong";

  # Offline by construction: the launcher unshares a NETWORK NAMESPACE for the game, so propnix's offline
  # guarantee is enforced by the kernel rather than by trusting the title and its bundled SDKs. Safe here
  # because this game is single-player like its predecessor; the exe links no socket library at all.
  online = false;
  fetchInfo = (lib.importJSON ./versions.json).fetchInfo;
  # lib/modules/unity-player.nix derives the ARM64 platform from the x64 row's Unity release.
  # Prefer it wherever runnable. The x64 player remains selectable on aarch64 via FEX + ARM64EC Mono.
  platformPreference = [
    "aarch64-windows"
    "x86_64-windows"
  ];
  exe = "Hollow Knight Silksong.exe";
  # Art-led title: gamescope enlarges a smaller image by whole multiples only, so the art stays crisp.
  gamescope.scaler = "integer";
  # Full-color icon auto-extracted from the exe's PE resources (icon.auto default). Symbolic vendored (CC BY-SA 4.0).
  icon.symbolic = ./hollow-knight-silksong-symbolic.svg;

  # Save: Unity persistentDataPath (Company/Product from the payload's goggame-*.info: "Team Cherry" /
  # "Hollow Knight Silksong"), bound to the app's host save dir ($PROPNIX_SAVE_DIR/$PROPNIX_APPID,
  # default $XDG_DATA_HOME/propnix-saves/hollow-knight-silksong).
  saveBinds = [
    {
      src = "$PROPNIX_SAVE_DIR/$PROPNIX_APPID";
      dst = "AppData/LocalLow/Team Cherry/Hollow Knight Silksong";
    }
  ];

  wine = lib.mkMerge [
    (presets.unity.framePacing "Software\\Team Cherry\\Hollow Knight Silksong")
    {
      # The x64 player loads GalaxyCSharpGlue, so cover both copies of the SDK it can find.
      # The ARM64 player skips x64 plugins. Silksong catches the missing glue and continues offline
      # (docs/research/silksong-galaxy-and-boot.md).
      galaxyStubDlls = [
        "Hollow Knight Silksong_Data/Plugins/x86_64/Galaxy64.dll"
        "Galaxy64.dll"
      ];
    }
  ];
}
