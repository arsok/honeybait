<div align="center">
  <img src="docs/Icon.png" width="128" height="128" alt="honeybait icon">
  <h1>honeybait</h1>
  <p>Leaves fake secret files around.<br>If some process opens one, you'll know.</p>
</div>

![honeybait screenshot](docs/Screenshot.png)

**honeybait** is a Mac app that alerts you if someone touches your secrets.

Supply-chain attacks and info-stealers go after SSH keys, crypto wallets and saved browser passwords.

honeybait places such fake secrets on your Mac as honeypots.

Nothing you use should ever open them. If a process does, you get an alert and see exactly which one it was.

## What it does

- **15 honeypots** sit in `~/secrets` from the start: SSH, GPG, age and TLS keys, an `.env`, a wallet keystore and recovery phrase, Chrome and Firefox password files.
- **In case of unexpected access** honeybait alerts you, giving the process's name, PID, path and signing details.
- **Apple System processes** are checked for Apple's signature, excluding them from false-positive alerts.
- **Trust** a process you expect, like your backup app, and its alerts stop.

## Get it

[![Download for macOS 26](https://img.shields.io/badge/Download-for_macOS_26-0B8187?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/arsok/honeybait/releases/latest)

honeybait needs macOS 26 or later.

## Run it

1. Install honeybait in one of two ways:
    - Download the DMG from [Releases](https://github.com/arsok/honeybait/releases/latest), drag honeybait to Applications and open it;
    - Build it yourself with the install script (requires Command Line Tools):
      ```sh
      git clone https://github.com/arsok/honeybait.git
      cd honeybait
      bash scripts/install.sh
      ```
2. If you used the DMG, macOS blocks the first launch. Open **System Settings › Privacy & Security** and click **Open Anyway**.
3. Click **Enable Background Service** and enter your password.
4. Click **Open System Settings** and turn on honeybait in **Full Disk Access**.
5. Allow notifications, then click **Test Alert** to see one.

> [!TIP]
> honeybait monitors only while it's running, so it asks before you quit. Turn on **Launch at Login** in its menu bar menu to ensure continuous monitoring.

### Permissions

honeybait asks for a few things during setup, each for one reason:

* **Background Service** monitors your honeypots. It runs Apple's [`eslogger`](https://keith.github.io/xcode-man-pages/eslogger.1.html), which needs administrator rights, so macOS asks for your password to install it. After an update, it asks once more.
* **Full Disk Access** lets honeybait see which process opened a honeypot.
* **Notifications** are optional. They let alerts reach you while the window is closed.
* **Launch at Login** is optional and off at first. It starts honeybait with only its menu bar icon.

Nothing leaves your Mac. honeybait has no account and no analytics, and it never connects to the internet.

## Safety

* **Your files stay yours.** honeybait writes only its own honeypots. It never overwrites or moves a file it didn't create, and picks a free name when one is in use.
* **Every honeypot is fake.** The keys are public test keys or random values.

## License

honeybait is licensed under the Apache License 2.0. See [License](License).
