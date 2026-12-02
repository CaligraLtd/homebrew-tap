---
name: adding-casks
description: Adds a Homebrew cask to this tap for Linux software mainline Homebrew does not package, covering upstream artifact research, cask conventions, the auto-bump trio (fetch script, bump script, GitHub Actions workflow), and local verification. Use when the user asks to add, package, or bump a cask, mentions casks, formulas, brew packaging, livecheck, rpm2cpio or deb extraction, `.desktop` file handling, or asks why an existing cask or bump workflow behaves the way it does.
---

# Adding a cask to the tap

Every auto-updating cask in this tap is four files plus a README line:

- `Casks/<name>-linux.rb`
- `scripts/fetch-<name>-version` (version + SHA256 from upstream)
- `scripts/bump-<name>-cask` (writes them into the cask)
- `.github/workflows/bump-<name>.yml` (daily cron, PR, auto-merge)

Read two or three existing casks first. `signal-desktop-linux` (single arch, `.deb`), `warp-linux` (dual arch, `.rpm`), and `google-chrome-linux` (extra install-time behaviour) cover most patterns.

`brew bump --tap <tap> --cask` can drive updates from each cask's `livecheck` block instead of the trio, which would make the scripts redundant. Match the tap's existing trio pattern instead of introducing a second mechanism.

## Work in a worktree

Work in a git worktree (`git worktree add`); a new cask adds several files plus a README edit, and verification runs installs against the tree.

The worktree changes two things. `scripts/test-install` bind-mounts the tree it runs from and therefore tests the worktree copy directly.

The tap-clone copy in §5 goes stale on every edit; re-copy before each `brew livecheck` or `brew install` run to avoid testing an older revision.

## 1. Probe upstream before writing anything

The answers determine the whole cask. Do this in a temp directory, not in the repo.

Find a version endpoint. JSON or repository metadata beats scraping a download page:

```bash
curl -s "https://vendor.example/api/version" | jq .
```

Probe which arches exist rather than assuming:

```bash
for a in x86_64 aarch64 arm64; do
  printf "%-8s " "$a"
  curl -sIL -o /dev/null -w "%{http_code} %{url_effective}\n" \
    "https://vendor.example/latest/app_${a}.rpm"
done
```

A `latest` URL that redirects to a versioned CDN path gives both the URL template and the current version.

Look for a published checksum before defaulting to download-and-hash. A daily bump that pulls hundreds of MB per arch is slow and times out more often than a metadata request. In rough order of likelihood:

- rpm repodata: `repomd.xml` names `primary.xml`, whose `<checksum>` per package is the SHA256 (`google-chrome-linux`, `warp-linux`).
- apt `Packages` metadata, which lists `Version` and `SHA256` per record (`signal-desktop-linux`).
- A `.sha256` sidecar next to the artifact (`tailscale-linux`), doubling as an existence check for that version.
- A vendor update API with a hash field (`visual-studio-code-linux`), or a GitHub release asset's `digest` (`zed-linux`, `framework-tool`).

Some vendors publish nothing (Zoom, 1Password, Cursor); those fetch scripts download the artifact and pipe it through `sha256sum`.

If the artifact is a signed RPM, verify it in the fetch script and pin the fingerprint (§4). Check with:

```bash
rpm -qpi app.rpm | grep -i signature
```

Extract the payload and inspect its contents:

```bash
rpm2cpio app.rpm | cpio -idm --quiet      # rpm
ar x app.deb && tar -xf data.tar.xz       # deb
```

Find the real entry point (`/usr/bin/foo` is often a symlink into `/opt`), the `.desktop` file, and the icon plus its pixel size (`file icon.png`).

Because the Workbench image is not Fedora Workstation, check which shared libraries the binary needs and does not bundle:

```bash
LD_LIBRARY_PATH=. ldd opt/app/app | grep 'not found' | sort -u
```

Anything missing needs a `depends_on formula:` and, usually, a symlink into the app's own library directory (Zoom's `ZoomLauncher` overwrites `LD_LIBRARY_PATH` before exec'ing the real binary, making an exported path ineffective).

Launchers vary. If one resolves its install directory through `/proc/self/exe`, Homebrew's `binary` symlink works. Test that before relying on it by symlinking the launcher into a temp directory and running it.

## 2. Write the cask

Name it `<upstream>-linux`. Conventions across the tap:

- `os linux: "linux"` on every cask.
- Single arch: `depends_on arch: :x86_64`. Omit the `arch intel:/arm:` block on single-arch casks; it exists only to interpolate `#{arch}` into a URL.
- Dual arch: `sha256 arm64_linux: "...", x86_64_linux: "..."`.
- `url` points at the versioned CDN path, never `latest`. Omit `verified:`; Homebrew deprecated it.
- `livecheck` is mandatory (`strategy :json` for a version API, `:page_match` for apt/rpm metadata, `:github_latest` for GitHub releases). Verify it with `brew livecheck` (§5) before committing.
- Extract the payload in `preflight` with `system_command`, then rewrite the `.desktop` file's `Exec=` to `#{HOMEBREW_PREFIX}/bin/<binary>` and `Icon=` to the absolute installed icon path.
- `.desktop` files and icons go to `#{Dir.home}/.local/share/...` via `artifact` blocks (`google-chrome-linux` uses `HOMEBREW_PREFIX/share`; newer casks do not).
- `zap trash:` lists user-level paths only; a user-run `zap` cannot remove root-owned paths.
- If the `.desktop` file has a `MimeType=` line (URL schemes and file types alike), run `update-desktop-database` on `~/.local/share/applications` in `postflight`, in both `shared_prefix` branches. Without it GIO resolves none of the types and `scripts/test-install` fails the cask. Check for `MimeType=` in the payload extracted in §1; details and the block to copy live in `.agents/DESKTOP-INTEGRATION.md`.

User-editable config files are never `artifact` targets. An `artifact` is cask-owned: it moves the file in on install and back out on uninstall, and errors when the target exists (`It seems there is already a Generic Artifact at ...`). Pointing one at `~/.config/<app>/settings.json` breaks every upgrade after the first install. Write those files from `postflight` instead, seeded once behind a `File.exist?` guard when the user owns the value, or set on every install when Workbench enforces it (Zoom's `showSystemTitlebar`, Chrome's `custom_chrome_frame`). Because `postflight` runs only after artifact placement succeeds, a failed install leaves no config behind.

### Window decorations

Because Workbench draws window decorations in Composer, an app should use the system title bar rather than its own. Most apps that draw client decorations have a setting for this, and casks set it: Zed's `"window_decorations" => "server"`, VS Code's `"window.titleBarStyle" => "native"`, Chrome's `custom_chrome_frame = false`, Zoom's `showSystemTitlebar=true` in `~/.config/zoomus.conf`.

Find the setting by launching the app, toggling the option in its preferences, and diffing its config file to see which key changed; then set that key in `postflight`.

Check the result after installing. A decorated window has the Workbench title bar and buttons; an undecorated one has the app's own. If the app has no such setting, or the window remains undecorated with it set, say so plainly and list what you tried.

## 3. Comments

Comment only what the code cannot show: an upstream quirk, a constraint ruling out the obvious approach, or where a pinned fingerprint came from. Write no comment restating the next line, no explanation of why signature checks are good, and no unverified vendor claims. Match the comment density of existing casks in `Casks/`.

## 4. The bump trio

Copy the closest existing set and adjust:

- Use `jq` for JSON, never `python3`. `jq -er` exits non-zero on a null result.
- Fetch script outputs `KEY=VALUE` lines only (`VERSION=`, `SHA256=`, or `SHA256_ARM64=`/`SHA256_X86_64=`) for appending to `$GITHUB_OUTPUT`.
- Bump script exits 0 without changes when already at that version, verifies the artifact URL returns 200, updates the cask with `sed`, and echoes `CHANGED=true`.
- If the artifact is signed, verify before emitting the hash: import the vendor key into a throwaway `--dbpath`, require `rpmkeys --checksig` to exit 0 (digest coverage) and match the pinned fingerprint (key coverage). Both checks are required because the header signature stays valid when the payload is altered. Because `ubuntu-latest` lacks `rpmkeys`, the workflow installs `rpm` first.
- Workflow: copy `bump-signal.yml` (daily `0 8 * * *`, branch `auto/<name>`, commit and title `chore(<name>): bump to $VERSION`, `HOMEBREW_TAP_PAT` because the default token cannot trigger CI on its own PR, then `gh pr merge --auto`).

Run the fetch script in a container matching CI's tool set to confirm it has no undeclared dependency:

```bash
podman run --rm -v "$PWD:/tap:ro,z" fedora:43 bash -c \
  'dnf install -y -q rpm curl jq >/dev/null 2>&1; /tap/scripts/fetch-<name>-version'
```

## 5. Verification ladder

Run all of these before proposing a commit:

```bash
bash -n scripts/fetch-<name>-version
brew style Casks/<name>-linux.rb        # Cask/InstallSteps offenses from the shared_prefix branches are expected
scripts/test-install <name>-linux       # full install in fedora:43 via podman
```

Because `brew` errors on casks outside a tap, copy the cask into the local tap clone for `livecheck` and host installs:

```bash
TAP=$(brew --repository caligraltd/tap)
cp Casks/<name>-linux.rb "$TAP/Casks/"
HOMEBREW_NO_INSTALL_FROM_API=1 brew livecheck --cask caligraltd/tap/<name>-linux
HOMEBREW_NO_INSTALL_FROM_API=1 HOMEBREW_NO_AUTO_UPDATE=1 \
  brew install --cask caligraltd/tap/<name>-linux
```

Delete that copy once the PR merges, or `brew update` hits an untracked-file conflict.

After a host install, inspect the installed artifacts rather than trusting the log:

```bash
ls -l "$(brew --prefix)/bin/<binary>"
grep -E '^(Exec|Icon)=' ~/.local/share/applications/<App>.desktop
gio mime x-scheme-handler/<scheme>
```

Do not launch a GUI app to verify it without asking; it opens a window on the user's screen. Because window decorations require a live window check, ask the user to launch it (or ask permission to launch it yourself) and report what the window looks like.

## 6. Merge and clean up

Add the `brew install --cask <name>-linux` line to the README. New-cask commits use a subject and no body:

```
feat(<name>): add cask with auto-bump workflow
```

Push the branch, open the PR, and leave the worktree in place until it merges. Confirm the commits are on `origin/main` before removing anything:

```bash
git fetch origin && git log --oneline origin/main | head -5
```

Because removing a worktree discards anything remaining only on its branch, run `git worktree remove <path>` and `git branch -d <branch>` only after that check. Delete the tap-clone copy from §5 at the same time.

## Formulas and source-only software

The tap is casks only. A formula fits only when the software is a CLI built from source whose dependencies are ordinary Homebrew formulae; follow Homebrew's formula docs and keep the same bump trio.

For heavy source-only GUI apps (Qt/C++ media tools such as xstudio or OpenRV), do not write a from-source formula. Users should not sit through multi-hour dependency compiles, and these projects vendor their own dependency systems (vcpkg, pinned Qt SDK) instead of using Homebrew formulae. Build once in a container, host a relocatable archive, and cask that archive.

Build on the toolchain upstream supports, usually older than Fedora's current toolchain: 2023-era dependency sets fail on gcc 13+ (dropped transitive `<cstdint>`, C++98 sources, CPython miscompiles), and an older glibc runs forward onto Workbench while the reverse fails. Persist the Qt install, dependency sources, and build cache on a bind mount so failed runs resume in minutes.
