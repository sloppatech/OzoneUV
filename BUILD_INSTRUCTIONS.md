# Building OzoneUV

- [Windows](#windows)
- [Linux](#linux)
- [macOS](#macos)

`.github/workflows/build.yml` builds and runs the self-test on all three.
Every build gives bit-identical results: the same model and settings give the
same UVs on any platform.

## Windows

Needs the Odin compiler (`dev-2026-10`, the version the releases are made
with). The C libraries (`lib\xatlas.lib`, `lib\ufbx.lib`,
`lib\ozone_image.lib`) are prebuilt in the repository.

```
odin build . -out:OzoneUV.exe -o:speed -resource:assets/OzoneUV.rc
```

- `build_release.bat` makes the release build in `release\`.
- `build_deps.bat` rebuilds the C libraries (needs Visual Studio's C++ tools).
- `build_dll.bat` builds `ozoneuv.dll` into `release\` (see `docs/dll.md`).
- `tools\make_logo.ps1` redraws the icon from `OzoneUV_Logo.svg`.

## Linux

A Linux binary depends on the distribution's C library, so building from
source is the reliable way. It takes a few minutes.

**1. Packages:** a C and C++ compiler, clang (Odin links with it), and the
X11 and OpenGL development files.

| Distribution | Command |
|---|---|
| Debian, Ubuntu, Mint | `sudo apt install build-essential clang libx11-dev libgl-dev` |
| Fedora | `sudo dnf install gcc-c++ clang libX11-devel mesa-libGL-devel` |
| Arch, Manjaro | `sudo pacman -S base-devel clang libx11 mesa` |
| openSUSE | `sudo zypper install gcc-c++ clang libX11-devel Mesa-libGL-devel` |

**2. Odin:** the release `dev-2026-10` from
[odin-lang.org](https://odin-lang.org/docs/install/), with `odin` on the
PATH. Unpack it somewhere you can write to (your home folder): the first
build adds Odin's `vendor:stb` libraries to it, which Odin does not ship for
Linux.

**3. Build and check:**

```
git clone https://github.com/sloppatech/OzoneUV.git
cd OzoneUV
./build_deps.sh          # lib/xatlas.a, lib/ufbx.a, lib/ozone_image.a, vendor:stb
./build.sh release       # release/OzoneUV
./release/OzoneUV --selftest
```

`--selftest` should end with `all passed`. `./build.sh` without `release`
makes a debug build in `out/`.

**Notes:**
- **Wayland:** OzoneUV's window uses X11, so on a Wayland desktop it runs
  through XWayland (included with GNOME, KDE Plasma and most others). A
  desktop without XWayland needs it installed. The command line
  (`OzoneUV IN OUT`) needs no display at all.
- **File dialogs** use zenity or kdialog when installed; without either,
  drop files on the window or pass them on the command line.
- **musl** (Alpine and similar) is untested.
- Other differences from Windows: [docs/platforms.md](docs/platforms.md).

## macOS

Needs the Odin compiler (`dev-2026-10`) and Xcode's command line tools
(`xcode-select --install`). Then the same steps as on Linux:

```
./build_deps.sh
./build.sh release
./release/OzoneUV --selftest
```

Builds are for Apple Silicon (Odin has no Intel macOS release). A downloaded
build is unsigned: open it the first time with right-click → Open, or run
`xattr -d com.apple.quarantine OzoneUV`. File dialogs use osascript.
