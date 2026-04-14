# DMS Package Updates

A [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell) widget that checks for pending **APT** and **Flatpak** updates and lets you run them directly from the bar.

![Screenshot](https://raw.githubusercontent.com/phaleixo/dms-deb-update/main/screenshot.png)

## Features

- Shows total pending update count in the bar pill
- Lists available APT package updates with version numbers
- Lists available Flatpak app updates with remote origin
- **Update APT** button — opens a terminal and runs `sudo apt update && sudo apt upgrade -y`
- **Update Flatpak** button — opens a terminal and runs `flatpak update -y`
- Configurable refresh interval
- Configurable terminal application

## Installation


```bash
cp -r dms-deb-update ~/.config/DankMaterialShell/plugins/
```

Then enable the widget in the DMS Plugins tab and add it to DankBar.

## Configuration

| Setting              | Default     | Description                                                     |
| -------------------- | ----------- | --------------------------------------------------------------- |
| Terminal Application | `alacritty` | Terminal used to run updates (`kitty`, `foot`, `ghostty`, etc.) |
| Refresh Interval     | `60` min    | How often to check for updates (5–240 min)                      |
| Show Flatpak Updates | `true`      | Toggle Flatpak section on/off                                   |

## Requirements
- `aptitude` sudo apt install aptitude
- `apt` (standard on Debian/Ubuntu-based systems)
- `flatpak` (optional, can be disabled in settings)
- A terminal emulator that accepts `-e` to run a command

## License

MIT
