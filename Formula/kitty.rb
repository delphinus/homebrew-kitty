# typed: false
# frozen_string_literal: true

# kitty, built from source with a Nerd Font cell sizing fix that upstream does
# not carry. See the README of this tap for what the patches do and why.
class Kitty < Formula
  desc "GPU-based terminal emulator, patched for non-mono Nerd Fonts"
  homepage "https://github.com/kovidgoyal/kitty"
  url "https://github.com/kovidgoyal/kitty/releases/download/v0.51.1/kitty-0.51.1.tar.xz"
  sha256 "d10050949feed8bfa584eb28c2a458996aa6e96d9c6b199f8f03980e37c42312"
  license "GPL-3.0-only"
  revision 1

  livecheck do
    url "https://github.com/kovidgoyal/kitty/releases/latest"
    strategy :header_match
    regex(%r{tag/v?(\d+(?:\.\d+)+)}i)
  end

  bottle do
    root_url "https://github.com/delphinus/homebrew-kitty/releases/download/kitty-0.51.1"
    sha256 cellar: :any, arm64_tahoe: "73858ce7c6c786310813ac27364b09621aeb4c1ac2b116f515ede874558e0071"
  end

  depends_on "go" => :build
  depends_on "pkgconf" => :build
  depends_on "simde" => :build
  # The slang resource below is the aarch64 build.
  depends_on arch: :arm64
  depends_on "harfbuzz"
  depends_on "libpng"
  depends_on "little-cms2"
  depends_on :macos
  depends_on "openssl@3"
  depends_on "python@3.14"
  depends_on "xxhash"

  # setup.py bundles this font into the app and refuses to build without it.
  resource "symbols-nerd-font" do
    url "https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1/NerdFontsSymbolsOnly.zip"
    sha256 "fdca3682534f6f65e1ccb2345b0362ccf67d9b8eca7c8025330946e93e2473bc"
  end

  # 0.49 compiles kitty's shaders with the Slang compiler, and needs it again at
  # runtime for custom shaders. Homebrew has no shader-slang formula, so take
  # the upstream binary release, as kitty's own CI does. The version is the one
  # pinned in kitty's bypy/sources.json.
  resource "slang" do
    url "https://github.com/shader-slang/slang/releases/download/v2026.14.1/slang-2026.14.1-macos-aarch64.tar.gz"
    sha256 "92da7ab6226dd951037cd85397f830ae78fe40fbbb8928882e0b2654e468fdd4"
  end

  # Center a private use symbol in the cells it is rendered over: kitty meant to
  # but passed the flag to the preceding run instead.
  patch do
    url "https://github.com/delphinus/kitty/commit/12ac10533d186cfaa4abb2eabaf604962b47fcdb.patch?full_index=1"
    sha256 "b6fdc7bc509af2b4ed8b4229cdf64d899710dcac9e08ad15086235cdfd3b99c6"
  end

  # Give a private use symbol the cells of its advance as well as of its ink,
  # so that a narrow icon in a square advance is not put in a single cell.
  patch do
    url "https://github.com/delphinus/kitty/commit/ead887c367f5c32bba7fc3bd132e4aab702d24ec.patch?full_index=1"
    sha256 "520b2c2a21b46e380d2fb02c510baeac1bdbc18b7930169c715b435991e54d86"
  end

  # launch --keep-focus raised kitty above the application in use when kitty
  # did not have the focus. Fixed upstream after 0.51.1 (kovidgoyal/kitty#11127);
  # this is a backport to 0.51.1. Drop it when bumping to a release that has it.
  patch do
    url "https://github.com/delphinus/kitty/commit/9b50c97f8921dec1429f8c7fb0e35a7ee7171575.patch?full_index=1"
    sha256 "e2a74cce3259af2d491a9113ee45afeb7dc3f9cf7cf5060b65e7569a55fd3c13"
  end

  def install
    resource("symbols-nerd-font").stage do
      (buildpath/"fonts").install "SymbolsNerdFontMono-Regular.ttf"
    end

    # slangc finds its dylibs through @loader_path/../lib, so keep the layout.
    # libslang-llvm.dylib is 102MB and only serves the CPU and host targets,
    # which kitty never asks for: it compiles to GLSL.
    resource("slang").stage do
      libexec.install "bin"
      (libexec/"lib").install Dir["lib/*.dylib"] - ["lib/libslang-llvm.dylib"]
      (libexec/"lib").install Dir["lib/slang-standard-module-*"]
    end
    # Homebrew rewrites the install names in the dylibs, which invalidates their
    # signatures, so it signs them ad-hoc again. The binaries keep the vendor
    # signature, and dyld refuses to map an ad-hoc dylib into a process with a
    # Team ID. Sign the binaries ad-hoc too, so that the whole set agrees.
    libexec.glob("bin/*").each do |f|
      system "codesign", "--force", "--sign", "-", f if f.mach_o_executable?
    end
    ENV["SLANGC"] = libexec/"bin/slangc"

    # NOTE: setup.py copies the compiled shaders into the bundle before the
    # step that compiles them (package() copies, then create_macos_bundle_gunk
    # -> build_static_kittens -> build_shaders compiles), so on a clean tree the
    # copy dies with FileNotFoundError. Hand it an empty directory and install
    # the real shaders afterwards.
    (buildpath/"shaders").mkpath

    system formula_opt_bin("python@3.14")/"python3.14", "setup.py", "kitty.app"

    (buildpath/"kitty.app/Contents/Resources/kitty/shaders").install Dir["shaders/*"]

    # NOTE: setup.py copies the source tree into the bundle through a filter
    # that allows py, slang, glsl and so, which drops every .pipeline file that
    # ships with kitty. A shader named on custom_shaders then loads with a
    # constructed pipeline rather than the one upstream wrote for it, and the
    # names that exist only as a pipeline (dim-inactive-windows, crt-blue) do
    # not resolve at all.
    (buildpath/"kitty.app/Contents/Resources/kitty/kitty/shaders/custom")
      .install Dir["kitty/shaders/custom/*.pipeline"]

    # Custom shaders are compiled while kitty runs, and kitty looks slangc up in
    # PATH unless $SLANGC says otherwise. A kitty started from the Dock inherits
    # only /usr/bin:/bin:/usr/sbin:/sbin from launchd and so finds neither, and
    # reports "No such file or directory: 'slangc'" for every shader. Name it in
    # the bundle instead. The opt path keeps this valid while the app runs
    # through an upgrade.
    plist = buildpath/"kitty.app/Contents/Info.plist"
    system "/usr/libexec/PlistBuddy", "-c",
           "Add :LSEnvironment:SLANGC string #{opt_libexec}/bin/slangc", plist

    prefix.install "kitty.app"
    bin.install_symlink libexec/"bin/slangc"
    bin.install_symlink prefix/"kitty.app/Contents/MacOS/kitty"
    bin.install_symlink prefix/"kitty.app/Contents/MacOS/kitten"
    man1.install Dir["docs/_build/man/*.1"]
    (share/"terminfo").install Dir["terminfo/*"]
  end

  # NOTE: Compile the Python sources in the bundle. setup.py does this only for
  # the frozen build that upstream ships, so a kitty.app built here carries
  # bare .py files and kitty writes __pycache__ into its own bundle as it runs.
  # That breaks any signature that seals the bundle's resources, and a privacy
  # permission such as Full Disk Access is refused while the signature is
  # invalid. This cannot happen in install, because `brew bottle` deletes
  # every .pyc and __pycache__ in the keg (Keg#delete_pyc_files!), so a poured
  # bottle would carry none.
  #
  # The arguments follow upstream's compile_python() in setup.py: every
  # optimization level, unchecked-hash .pyc files, which Python never rewrites
  # (and which come out the same if this runs again), and no
  # shell-integration/ssh/bootstrap.py, which is sent to the remote rather than
  # imported.
  post_install_steps do
    run "{{HOMEBREW_PREFIX}}/opt/python@3.14/bin/python3.14",
        args:           ["-I", "-c", <<~'PYTHON', "{{HOMEBREW_PREFIX}}/opt/kitty/kitty.app/Contents/Resources/kitty"],
          import compileall, py_compile, re, sys
          ok = compileall.compile_dir(
              sys.argv[1],
              rx=re.compile(r".*/shell-integration/ssh/bootstrap\.py"),
              force=True,
              optimize=(0, 1, 2),
              quiet=1,
              invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH,
              ddir="",
          )
          sys.exit(0 if ok else 1)
        PYTHON
        writable_paths: ["kitty.app/Contents/Resources/kitty"],
        writable_base:  :prefix
  end

  def caveats
    <<~EOS
      Homebrew does not link .app bundles, so kitty.app lives in the Cellar:
        #{opt_prefix}/kitty.app

      To make it visible to Spotlight, Launchpad and the Dock:
        ln -sfn #{opt_prefix}/kitty.app ~/Applications/kitty.app

      The opt path above is stable across upgrades, so the symlink only has to
      be made once.
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/kitty --version")
    assert_match version.to_s, shell_output("#{bin}/kitten --version")
  end
end
