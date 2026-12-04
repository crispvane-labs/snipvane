# Linux, SteamOS & BSD Input Driver (`drivers/linux-daemon` — `text-expander-linux-daemon`)

## Responsibilities & Implemented Primitives
- **Wayland Portal-First Selection (`select_unix_backend`, `UnixEnvSnapshot`):** Prefers XDG Desktop Portal `org.freedesktop.portal.RemoteDesktop` / `libei` (`WaylandPortalLibei`), supports X11 `XTest` (`X11XTest`), falls back to `/dev/uinput` (`LinuxEvdevUinput`) exclusively on `#[cfg(target_os = "linux")]`, and blocks injection inside SteamOS Gamescope Gaming Mode (`SteamOsGamingModeBlocked`).
- **Linux-Isolated `evdev`/`uinput` (`src/evdev_linux.rs`):** All Linux `struct input_event` / `EV_KEY` / `/dev/uinput` abstractions sit strictly behind `#[cfg(target_os = "linux")]` so FreeBSD and OpenBSD (`PlatformKind::Bsd`) targets compile cleanly.
- **Screen Lock & Concealed Clipboard Guards (`UnixSecureProbe`, `UnixPortalSink`):** Pauses on `org.freedesktop.ScreenSaver`, `org.freedesktop.login1` locks, `org.gnome.seahorse`, and `pinentry`, and marks temporary clipboard writes with `x-kde-passwordManagerHint=secret`.
- **Linux Packaging Templates (`packaging/`):** Includes hardened `text-expander.service` (`systemd --user`) and `99-text-expander-uinput.rules` (`udev`) templates without altering the current host OS.
