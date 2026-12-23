# Scoping: macOS application installers ("Nix casks") for nix-darwin

Status: **draft scoping document**, not an implementation.

## Motivation

Homebrew remains on macOS installations for cases that Nix's store layout
cannot express directly:

- vendor `.app` bundles that expect a writable copy in `/Applications`, whose
  Sparkle/DevMate updater replaces the bundle in place;
- vendor `.pkg` installers that write to `/Library`, register `pkgutil`
  receipts, install launch daemons, or ship kernel/system extensions;
- proprietary or non-redistributable apps that cannot live in binary caches and
  are not practical to patch/re-sign without breaking TCC identity.

The goal is to let nix-darwin declaratively own such installs without cloning
Homebrew's cask DSL or catalog: Nix continues to fetch/build and version the
artifact, while a small activation layer performs the native macOS install
action and records what it did.

## What already exists

- `modules/system/applications.nix` already copies `.app` bundles from
  `environment.systemPackages` into `/Applications/Nix Apps` with `rsync`, and
  checks App Management TCC permission before activation.
- Home Manager (separate repository) has `targets.darwin.copyApps`, which
  copies `home.packages` apps into `~/Applications/Home Manager Apps` as real
  bundles (default for `home.stateVersion >= 25.11`, otherwise `linkApps`
  symlinks into the unindexed `/nix` store).
- `programs.mas` installs App Store apps via Nix-owned `mas`.
- Branch `pkg-installers` on `huaxel/nix-darwin` (not yet upstream) adds
  `system.pkgInstallers`: declarative `.pkg` installs with receipt tracking,
  choice XML, pre/post hooks, reboot/approval notices, and opt-in cleanup.
- `homebrew.*` remains the only way to install casks today; it delegates to
  `brew bundle` and requires Homebrew itself.

## Proposed split

Do not implement a single monolithic "nix-cask" engine. Two smaller layers
match the two macOS install mechanisms:

1. **`system.pkgInstallers`** (existing local branch) — vendor `.pkg` payloads,
   receipts, hooks, approvals, cleanup. Covers pkg-based casks.
2. **`system.applicationInstallers`** (working name) — declarative `.app`
   bundle installs from Nix derivations into `/Applications` (or a configured
   directory), with an activation manifest, cleanup, optional helper-binary
   links, and delegated self-updates. Covers app-bundle casks.

A later refactor could expose a thin `homebrew.casks`-compatible vocabulary on
top, but the implementation should stay derivations-plus-install-actions.

## `system.applicationInstallers` sketch

```nix
system.applicationInstallers = {
  example = {
    # Derivation containing the .app bundle (unmodified upstream artifact).
    source = pkgs.example-app;

    # Bundle path relative to `source`.
    bundle = "Example.app";

    # Version recorded in the manifest (defaults to the source derivation's
    # version if available; needed for version-change detection).
    version = "1.2.3";

    # Match Homebrew cask `auto_updates true`: if the destination already
    # exists, leave it alone so the vendor updater owns updates.
    autoUpdates = false;

    # Optional helpers to expose on PATH, relative to the bundle.
    binaries = [
      {
        name = "example-cli";
        path = "Contents/Helpers/example-cli";
      }
    ];

    # Cleanup script persisted while configured, like pkgInstallers.uninstall.
    uninstall = "";
  };
};

system.applicationInstallersCleanup = false;
```

Open naming alternatives: `system.appInstallers`, `system.macApplications`,
or extending `modules/system/applications.nix` under `system.applications.*`
(currently only the internal `system.build.applications` derivation exists).

### Activation behaviour

State directory: `/var/db/nix-darwin/application-installers/<name>.state`, with
persisted `<name>.uninstall` scripts when provided.

For each configured entry on activation (running as root):

1. Preflight:
   - verify `${source}/${bundle}` exists and is a directory ending in `.app`;
   - read `CFBundleIdentifier` and `CFBundleShortVersionString` from
     `Contents/Info.plist`;
   - if `codesign` exists and the source bundle is signed, verify with
     `codesign --verify --deep --strict` (a patched/re-signed bundle is allowed
     but must be documented as TCC-identity-fragile);
   - reject duplicate destination paths or duplicate bundle identifiers within
     this option, and warn (not assert) when the same identifier is declared in
     `homebrew.casks` (names differ from bundle IDs, so detection is
     best-effort via `mdfind`/LaunchServices).
2. Skip when state matches source path + version and destination bundle still
   verifies.
3. If `autoUpdates = true` and destination already exists:
   - compare installed `CFBundleShortVersionString` with pinned `version`;
   - skip replacement, log drift warning when versions differ;
   - never overwrite, because Sparkle/DevMate may have updated the bundle.
4. Otherwise install atomically:
   - copy to a staging path in the destination parent using a method that
     preserves resource forks, extended attributes, permissions and code
     signature (`ditto` or `rsync -aHAX`; avoid plain `cp` if xattrs matter);
   - for `autoUpdates = true` (and generally for Sparkle-updatable bundles),
     copy ownership must remain the primary user/admin and writable; root-owned
     read-only copies like `/Applications/Nix Apps` prevent in-place vendor
     updates. Read-only ownership may stay an option for Nix-owned apps;
   - swap: move old bundle to backup, move staging into place, remove backup;
   - update LaunchServices registration (`lsregister -f`) if needed;
   - write state only after the copy and post-checks succeed.
5. Cleanup when an entry is removed and `system.applicationInstallersCleanup`
   is enabled:
   - run the persisted uninstall script;
   - remove the destination bundle only when ownership/manifest indicates it was
     created by nix-darwin; decide whether to skip removal when the installed
     version drifted from the pinned baseline;
   - never delete user data in `~/Library`, Application Support, preferences.

Helper `binaries`: either symlink from `/run/current-system/sw/bin` during
activation, or generate a small build-env derivation per entry. This needs care
with `/run/current-system/sw/bin` rebuilds and is probably phase 2.

### `autoUpdates` semantics (Sparkle/DevMate delegation)

Analogous to Homebrew cask `auto_updates true`:

- `autoUpdates = false`: nix-darwin owns the destination; version bumps replace
  the bundle.
- `autoUpdates = true`: nix-darwin installs the pinned source only when the
  destination is missing, then delegates updates to the app. Declarative bumps
  to `version`/`source` do **not** overwrite an existing copy; an explicit
  refresh mechanism (environment variable or option, analogous to
  `brew upgrade --greedy`) is needed when the user wants to re-sync.
- Drift reporting should be visible in activation output, and ideally available
  as a check command, so pinned vs installed versions are observable.

### Explicit non-goals

- No Ruby cask DSL, no tap/catalog resolution, no automatic download/metadata
  scraping from Homebrew cask definitions. Artifacts come from nixpkgs
  derivations or user-written `fetchurl`/`requireFile` expressions.
- No TCC or System Extension/KEXT approval automation. Those remain user or
  MDM actions; the module should print manual approval instructions (as
  `pkgInstallers.requiresApproval` does) and never edit TCC databases.
- No code signing/notarization of patched bundles. This layer copies the
  unmodified upstream artifact so the vendor's designated requirement stays
  valid.
- No automatic uninstall of Homebrew casks; coexistence and migration remain
  explicit.

## Relationship to Homebrew / prior art

- Homebrew casks: copy upstream `.app` unmodified into writable `/Applications`,
  run vendor `.pkg` with `installer`, declare `auto_updates true` when the app
  self-updates, track cleanup with uninstall/zap stanzas.
- `brew-nix` (experimental overlay) packages casks as Nix store packages; it
  does not solve writable install paths, updater delegation, or TCC/extension
  identity, which this proposal isolates.
- nix-darwin `applications.nix` and Home Manager `copyApps` already prove the
  copy-into-standard-location activation pattern for store packages; this
  proposal extends that pattern to vendor artifacts with state and delegation.

## Upstream sequencing

1. Land `pkg-installers` (`system.pkgInstallers`) — covers pkg-based casks.
2. Add `system.applicationInstallers` with manifest, atomic copy, cleanup, and
   App Management permission checks reused from `applications.nix`.
3. Add optional helper binaries and drift reporting; reuse App Management TCC
   handling if activation may modify notarized bundles over SSH.
4. Discuss naming and possible consolidation with maintainers before adding a
   public option.

## Test plan

- Nix fixture test modelled on `tests/system-pkg-installers.nix`:
  fake tools (`codesign`, `lsregister`, `plutil`/`PlistBuddy` wrapper if
  needed) and fake `.app` bundles with `Info.plist`; override state directory
  and destination directory via environment variables in the activation
  fragment.
  Cases: fresh install; unchanged skip; source/version update replaces bundle;
  `autoUpdates = true` leaves existing bundle and reports drift; missing bundle
  fails; invalid signature fails; cleanup runs uninstall and removes state;
  cleanup skips drifted copy; two entries with same bundle ID rejected.
- Real macOS validation: `codesign --verify --deep --strict`, `mdls`/`mdfind`
  and Launchpad visibility, `lsregister --dump`, activation over GUI and SSH,
  App Management prompt behavior, Sparkle update survival for an
  `autoUpdates = true` app.
- `nixfmt`, `just test` (fixture) and CI checks; no new dependency on Homebrew.

## Risks and open questions

- **Ownership vs self-updates**: activation runs as root; Sparkle needs a
  writable bundle. Chown strategy (`primaryUser`/admin) must be explicit, and
  differs between Nix-owned and delegated apps.
- **Pre-existing bundles**: the prototype refuses to replace a bundle it did
  not install unless `adoptExisting = true`, since an adopted bundle is
  replaced immediately and deleted by cleanup later (Homebrew similarly
  refuses without `--force`).
- **Changing `destination`**: the copy at the old location is removed after
  the new one is installed, except a drifted `autoUpdates` bundle, which is
  kept (same rule as cleanup).
- **Cleanup of drifted bundles**: deleting an app the vendor updated is
  destructive; default cleanup should be conservative and documented.
- **App Management TCC**: updating notarized bundles requires permission in
  newer macOS; reuse the existing applications.nix checks and messages.
- **Licensing/redistribution**: unfree and non-redistributable artifacts need
  `requireFile`; no binary cache benefit, and some licenses forbid packaging at
  all.
- **Launchpad/Spotlight**: `/Applications` copies are indexed; verify nested
  and custom destination behavior if a configurable directory is allowed.
- **Running apps**: atomic replacement while an app is running is normally
  fine (old inode), but quitting/relaunching should stay out of scope.
- **Multi-user Macs**: system installs are shared and writable ownership
  choice affects all accounts.
- **Naming/API**: whether this belongs in `system.applications.*`,
  `system.applicationInstallers`, or as a reusable helper shared with Home
  Manager's `copyApps`.

## Estimated effort

- Scoping/design: this document.
- Phase 1 (pkg installers): already implemented on local `pkg-installers`
  branch (~6 commits).
- Phase 2 (application installers): one module (~250-400 lines) plus a fixture
  test (~150-250 lines), docs/manual entry, and nix-darwin option docs.
- Phase 3 (drift reporting, binary links, polish): separate follow-up.
