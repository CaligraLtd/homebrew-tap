require "etc"

cask "google-chrome-linux" do
  arch arm: "aarch64", intel: "x86_64"
  os linux: "linux"

  version "158.0.8127.107"
  sha256 arm64_linux:  "343dc14d56236a05c33fe138c4cd2f03f28d26724bc8bbb47d25cd3df5096871",
         x86_64_linux: "064db0770a166e392d4b4d545b7651aeaf213d14a51105b3d777671b5d84816d"

  url "https://dl.google.com/linux/chrome/rpm/stable/#{arch}/google-chrome-stable-#{version}-1.#{arch}.rpm"
  name "Google Chrome"
  desc "Web browser from Google"
  homepage "https://www.google.com/chrome/"

  livecheck do
    url "https://dl.google.com/linux/chrome/deb/dists/stable/main/binary-amd64/Packages"
    regex(/^Package: google-chrome-stable\n(?:.+\n)*?Version: (\d+(?:\.\d+)+)/)
  end

  depends_on cask: "caligraltd/tap/microsoft-core-fonts-linux"
  depends_on cask: "font-noto-color-emoji"

  rpm = "google-chrome-stable-#{version}-1.#{arch}.rpm"
  icon = "#{Dir.home}/.local/share/icons/hicolor/256x256/apps/google-chrome.png"

  # Chrome links its own fontconfig, which writes `cache-12` files describing
  # the 3D emoji font as an outline font without colour. Homebrew's
  # fontconfig uses the same cache format and reads `~/.cache/fontconfig`
  # too, so it trusts those files and stops matching that font for emoji.
  # Mirror `/etc/fonts/fonts.conf` without the shared `~/.cache/fontconfig`
  # cachedir and with an absolute `/etc/fonts/conf.d` include so Chrome never
  # reads poisoned shared caches and Homebrew child processes keep system rules.
  fonts_conf = <<~XML
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
    <fontconfig>
      <dir>/usr/share/fonts</dir>
      <dir>/usr/local/share/fonts</dir>
      <dir prefix="xdg">fonts</dir>
      <dir>~/.fonts</dir>
      <match target="pattern">
        <test qual="any" name="family"><string>mono</string></test>
        <edit name="family" mode="assign" binding="same"><string>monospace</string></edit>
      </match>
      <match target="pattern">
        <test qual="any" name="family"><string>sans serif</string></test>
        <edit name="family" mode="assign" binding="same"><string>sans-serif</string></edit>
      </match>
      <match target="pattern">
        <test qual="any" name="family"><string>sans</string></test>
        <edit name="family" mode="assign" binding="same"><string>sans-serif</string></edit>
      </match>
      <match target="pattern">
        <test qual="any" name="family"><string>system ui</string></test>
        <edit name="family" mode="assign" binding="same"><string>system-ui</string></edit>
      </match>
      <include ignore_missing="yes">/etc/fonts/conf.d</include>
      <cachedir prefix="xdg">google-chrome/fontconfig</cachedir>
      <cachedir>/usr/lib/fontconfig/cache</cachedir>
      <config>
        <rescan>
          <int>30</int>
        </rescan>
      </config>
    </fontconfig>
  XML

  binary "#{staged_path}/opt/google/chrome/google-chrome"
  binary "#{staged_path}/opt/google/chrome/google-chrome", target: "google-chrome-stable"
  artifact "google-chrome.desktop",
           target: "#{Dir.home}/.local/share/applications/google-chrome.desktop"
  artifact "google-chrome.png",
           target: icon

  # Workbench 0.10.32 and older share a root-owned `/home/linuxbrew` prefix.
  # Homebrew chmods `$HOMEBREW_PREFIX/bin` after every `*_steps` block, which
  # fails there, so those machines keep the Ruby blocks.
  shared_prefix = !File.owned?("#{HOMEBREW_PREFIX}/bin")

  if shared_prefix
    preflight do
      system_command "bash",
                     args:         ["-o", "pipefail", "-c",
                                    "rpm2cpio #{rpm} | cpio -idm --quiet"],
                     chdir:        staged_path,
                     must_succeed: true

      # Copy icon
      icon_source = "#{staged_path}/opt/google/chrome/product_logo_256.png"
      raise "Icon file not found in RPM package" unless File.exist?(icon_source)

      FileUtils.cp icon_source, "#{staged_path}/google-chrome.png"

      # Use the desktop file from the RPM and update Exec paths to point to Homebrew
      desktop_file = "#{staged_path}/usr/share/applications/google-chrome.desktop"
      raise "Desktop file not found in RPM package" unless File.exist?(desktop_file)

      text = File.read(desktop_file)
      # Replace /usr/bin/google-chrome-stable with Homebrew path
      new_contents = text.gsub(%r{/usr/bin/google-chrome-stable}, "#{HOMEBREW_PREFIX}/bin/google-chrome")
      # Update icon path to use the one we copied
      new_contents = new_contents.sub(/^Icon=.*$/,
                                      "Icon=#{Dir.home}/.local/share/icons/hicolor/256x256/apps/google-chrome.png")
      # Update the MimeType entry to include custom scheme handlers
      new_contents = new_contents.sub(/^MimeType=/,
                                      "MimeType=x-scheme-handler/about;x-scheme-handler/unknown;")
      File.write("#{staged_path}/google-chrome.desktop", new_contents)

      # Set up initial preferences for Caligra Workbench
      if File.exist?("/etc/os-release")
        os_release = File.read("/etc/os-release")
        if os_release.include?("Caligra Workbench")
          preferences = {
            "browser"        => {
              "custom_chrome_frame" => false,
              "theme"               => {
                "is_grayscale" => true,
              },
              "window_placement"    => {
                "bottom"    => 940,
                "left"      => 0,
                "maximized" => false,
                "right"     => 1219,
                "top"       => 100,
              },
            },
            "first_run_tabs" => [
              "https://caligra.com",
              "https://lobste.rs/",
            ],
          }

          require "json"
          initial_prefs_path = "#{staged_path}/opt/google/chrome/initial_preferences"
          File.write(initial_prefs_path, JSON.pretty_generate(preferences))
        end
      end

      File.write("#{staged_path}/opt/google/chrome/fonts.conf", fonts_conf)

      # Inject a hook into Chrome's own launcher to enforce window decorations
      # on all profiles. initial_preferences only covers the Default profile;
      # this catches additional profiles on every launch.
      launcher = "#{staged_path}/opt/google/chrome/google-chrome"
      launcher_script = File.read(launcher)
      patch_block = <<~BASH
        for prefs in "$HOME/.config/google-chrome"/*/Preferences; do
          [ -f "$prefs" ] || continue
          tmp="${prefs}.tmp"
          jq '.browser.custom_chrome_frame = false | .browser.theme.is_grayscale = true' "$prefs" > "$tmp" 2>/dev/null && mv "$tmp" "$prefs"
        done
        # Until Chrome has its own font cache, the one it wrote before
        # `fonts.conf` existed is still in the shared directory.
        cache="${XDG_CACHE_HOME:-$HOME/.cache}"
        [ -d "$cache/google-chrome/fontconfig" ] || rm -f "$cache"/fontconfig/*.cache-12
        if [ -x /usr/bin/workbench-refresh-fontconfig ]; then
          /usr/bin/workbench-refresh-fontconfig --check-chrome >/dev/null 2>&1 || true
        fi
        case "${FONTCONFIG_FILE:-}" in
          ""|/etc/fonts/fonts.conf|*/etc/fonts/fonts.conf) FONTCONFIG_FILE= ;;
        esac
        if [ -z "${FONTCONFIG_FILE:-}" ] || [ ! -f "$FONTCONFIG_FILE" ]; then
          if [ -f /usr/share/caligra/google-chrome-fonts.conf ]; then
            export FONTCONFIG_FILE=/usr/share/caligra/google-chrome-fonts.conf
          else
            export FONTCONFIG_FILE="$HERE/fonts.conf"
          fi
        fi
      BASH
      launcher_script.sub!('exec -a "$0"', "#{patch_block}exec -a \"$0\"")
      File.write(launcher, launcher_script)
    end
  else
    preflight_steps do
      run "/bin/bash",
          args:  ["-o", "pipefail", "-c",
                  "rpm2cpio #{rpm} | cpio -idm --quiet"],
          chdir: "."

      copy "opt/google/chrome/product_logo_256.png", "google-chrome.png"

      write_file "opt/google/chrome/fonts.conf", fonts_conf

      copy "usr/share/applications/google-chrome.desktop", "google-chrome.desktop"
      inreplace "google-chrome.desktop", "/usr/bin/google-chrome-stable", "{{HOMEBREW_PREFIX}}/bin/google-chrome"
      inreplace "google-chrome.desktop", /^Icon=.*$/, "Icon=#{icon}", global: false
      inreplace "google-chrome.desktop", /^MimeType=/,
                "MimeType=x-scheme-handler/about;x-scheme-handler/unknown;"

      # Initial preferences for Caligra Workbench
      write_file "initial_preferences", <<~JSON
        {
          "browser": {
            "custom_chrome_frame": false,
            "theme": {
              "is_grayscale": true
            },
            "window_placement": {
              "bottom": 940,
              "left": 0,
              "maximized": false,
              "right": 1219,
              "top": 100
            }
          },
          "first_run_tabs": [
            "https://caligra.com",
            "https://lobste.rs/"
          ]
        }
      JSON
      run "/bin/sh", args: ["-c", "if grep -q 'Caligra Workbench' /etc/os-release 2>/dev/null; " \
                                  "then mv initial_preferences opt/google/chrome/initial_preferences; " \
                                  "else rm -f initial_preferences; fi"], chdir: "."
    end
  end

  if shared_prefix
    postflight do
      # Make Chrome installation directory root-owned for 1Password browser integration.
      # Only runs when 1Password is installed — no reason to require sudo otherwise.
      if Dir.exist?("#{HOMEBREW_PREFIX}/Caskroom/1password-gui-linux")
        chrome_dir = "#{HOMEBREW_PREFIX}/Caskroom/google-chrome-linux/#{version}/opt/google/chrome"
        if system("sudo", "chown", "-R", "root:root", chrome_dir)
          puts "Set Chrome directory to root ownership for 1Password integration"
        else
          puts ""
          puts "WARNING: Could not set Chrome directory to root ownership."
          puts "1Password browser integration requires Chrome to be in a tamper-proof location."
          puts ""
          puts "To set up manually, run:"
          puts "  sudo chown -R root:root #{chrome_dir}"
        end
      end

      # GIO reads mimeinfo.cache, not the desktop files, so Chrome is not a
      # browser to it until the cache is regenerated.
      apps_dir = "#{Dir.home}/.local/share/applications"
      system_command "/bin/sh",
                     args:         ["-c",
                                    "command -v update-desktop-database >/dev/null && " \
                                    "update-desktop-database #{apps_dir.shellescape}"],
                     must_succeed: false
    end
  else
    postflight_steps do
      # Inject a hook into Chrome's own launcher to enforce window decorations
      # on all profiles. initial_preferences only covers the Default profile;
      # this catches additional profiles on every launch.
      inreplace "opt/google/chrome/google-chrome", 'exec -a "$0"', <<~BASH.chomp, global: false
        for prefs in "$HOME/.config/google-chrome"/*/Preferences; do
          [ -f "$prefs" ] || continue
          tmp="${prefs}.tmp"
          jq '.browser.custom_chrome_frame = false | .browser.theme.is_grayscale = true' "$prefs" > "$tmp" 2>/dev/null && mv "$tmp" "$prefs"
        done
        # Until Chrome has its own font cache, the one it wrote before
        # `fonts.conf` existed is still in the shared directory.
        cache="${XDG_CACHE_HOME:-$HOME/.cache}"
        [ -d "$cache/google-chrome/fontconfig" ] || rm -f "$cache"/fontconfig/*.cache-12
        if [ -x /usr/bin/workbench-refresh-fontconfig ]; then
          /usr/bin/workbench-refresh-fontconfig --check-chrome >/dev/null 2>&1 || true
        fi
        case "${FONTCONFIG_FILE:-}" in
          ""|/etc/fonts/fonts.conf|*/etc/fonts/fonts.conf) FONTCONFIG_FILE= ;;
        esac
        if [ -z "${FONTCONFIG_FILE:-}" ] || [ ! -f "$FONTCONFIG_FILE" ]; then
          if [ -f /usr/share/caligra/google-chrome-fonts.conf ]; then
            export FONTCONFIG_FILE=/usr/share/caligra/google-chrome-fonts.conf
          else
            export FONTCONFIG_FILE="$HERE/fonts.conf"
          fi
        fi
        exec -a "$0"
      BASH

      # Make Chrome installation directory root-owned for 1Password browser integration.
      # Only runs when 1Password is installed; no reason to require sudo otherwise.
      if_path_exists "{{HOMEBREW_PREFIX}}/Caskroom/1password-gui-linux" do
        run "chown", args: ["-R", "root:root", "{{staged_path}}/opt/google/chrome"], sudo: true, must_succeed: false
        run "chmod", args: ["-R", "a+rX", "{{staged_path}}/opt/google/chrome"], sudo: true, must_succeed: false
        touch ".caligra-root-owned"
      end

      # GIO reads mimeinfo.cache, not the desktop files, so Chrome is not a
      # browser to it until the cache is regenerated.
      run "/bin/sh",
          args:           ["-c", "command -v update-desktop-database >/dev/null && " \
                                 "update-desktop-database #{Dir.home}/.local/share/applications"],
          writable_paths: [".local/share/applications"], writable_base: :home,
          must_succeed:   false
    end
  end

  if shared_prefix
    uninstall_preflight do
      # Restore ownership if directory is root-owned (from 1Password integration setup)
      chrome_dir = "#{HOMEBREW_PREFIX}/Caskroom/google-chrome-linux/#{version}/opt/google/chrome"
      if File.exist?(chrome_dir) && File.stat(chrome_dir).uid.zero?
        current_user = Etc.getpwuid(Process.uid).name
        current_group = Etc.getgrgid(Process.gid).name
        unless system "sudo", "chown", "-R", "#{current_user}:#{current_group}", chrome_dir
          raise "Could not restore ownership on #{chrome_dir}; leaving the installed version untouched. " \
                "Run `sudo chown -R #{current_user}:#{current_group} #{chrome_dir}` and retry."
        end
      end
    end
  else
    uninstall_preflight_steps do
      # Written by the postflight above and by 1password-gui-linux's setup. The
      # 1Password Caskroom is no guide here: a 1Password installed before
      # `*_steps` uninstalls without handing Chrome back. The marker is written
      # even if the chown failed, so a failure here is not fatal; if Chrome is
      # still root-owned, removing it fails anyway.
      if_path_exists ".caligra-root-owned" do
        run "/bin/sh",
            args:         ["-c", "chown -R \"$SUDO_UID:$SUDO_GID\" \"$1\"", "sh",
                           "{{staged_path}}/opt/google/chrome"],
            sudo:         true,
            must_succeed: false
      end
    end
  end

  zap trash: [
    "~/.cache/google-chrome",
    "~/.config/google-chrome",
  ]
end
