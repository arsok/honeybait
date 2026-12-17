<div align="center">
  <a href="#">
    <img src="docs/Icon.png" width="128" height="128" alt="honeybait icon">
  </a>
  <h1>honeybait</h1>
  <p>Leaves fake secret files around.<br>If some process opens one, you'll know.</p>
</div>

<a href="#">
  <img src="docs/Screenshot.png" alt="honeybait screenshot">
</a>

**honeybait** is a Mac app that alerts you if someone touches your secrets.

Supply-chain attacks and info-stealers go after SSH keys, crypto wallets and saved browser passwords.

honeybait places such fake secrets on your Mac as honeypots.

Nothing you use should ever open them. If a process does, you get an alert and see exactly which one it was.

## What it does

- **15 honeypots** sit in `~/secrets` from the start: SSH, GPG, age and TLS keys, an `.env`, a wallet keystore and recovery phrase, Chrome and Firefox password files.
- **In case of unexpected access**, honeybait alerts you, giving the process's name, PID, path and signing details.
- **Apple System processes** are checked for Apple's signature to avoid false-positive alerts.
- **Trust** a process you expect, like your backup app, and its alerts stop.

## Get it

[![Download for macOS 26](https://img.shields.io/badge/Download-for_macOS_26-0B8187?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/arsok/honeybait/releases/latest)

honeybait needs macOS 26 or later.

## Run it

### Quick install (recommended)

Open Terminal and run:

```sh
curl -fsSL https://raw.githubusercontent.com/arsok/honeybait/main/scripts/install.sh | bash
```

Downloads and installs the latest release into Applications.

<details>
<summary>Manual installation (DMG)</summary>

1. Download the latest [Honeybait release](https://github.com/arsok/honeybait/releases/latest).
2. Open the DMG and drag Honeybait to Applications.
3. Launch Honeybait.

</details>

<details>
<summary>Build from source</summary>

**Requires Xcode Command Line Tools.**

```sh
git clone https://github.com/arsok/honeybait.git
cd honeybait
bash scripts/build-and-install.sh
```

This builds and installs Honeybait locally.

</details>

If macOS blocks the first launch, open **System Settings → Privacy & Security** and click **Open Anyway**.

After launch:
1. Click **Enable Background Service** and enter your password.
2. Click **Open System Settings** and turn on honeybait in **Full Disk Access**.
3. Allow notifications, then click **Test Alert** to see one.

> [!TIP]
> honeybait monitors only while it's running. Turn on **Launch at Login** in the menu bar for continuous monitoring.

### Permissions

honeybait asks for a few things during setup, each for one reason:

- **Background Service** monitors your honeypots. It runs Apple's [`eslogger`](https://keith.github.io/xcode-man-pages/eslogger.1.html), which needs administrator rights.
- **Full Disk Access** lets honeybait see which process opened a honeypot.
- **Notifications** are optional. They let alerts reach you while the window is closed.
- **Launch at Login** is optional and off by default.

Nothing leaves your Mac. honeybait has no account or analytics, and the app itself never connects to the internet.

## Safety

- **Your files stay yours.** honeybait writes only its own honeypots. It never overwrites or moves a file it didn't create, and picks a free name when one is already in use.
- **Every honeypot is fake.** The keys are public test keys or random values.

## License

honeybait is licensed under the [Apache License 2.0](License).