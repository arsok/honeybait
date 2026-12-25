<div align="center">
  <picture>
    <img src="docs/Icon.png" width="128" height="128" alt="honeybait icon">
  </picture>
  <h1>honeybait</h1>
  <p>Leaves fake secret files around.<br>If some process opens one, you'll know.</p>
</div>

<p>
  <picture>
    <img src="docs/Screenshot.png" alt="honeybait screenshot">
  </picture>
</p>

<p><strong>honeybait</strong> is a Mac app that alerts you if someone touches your secrets.</p>

Supply-chain attacks and info-stealers go after SSH keys, crypto wallets and saved browser passwords.

honeybait places such fake secrets on your Mac as honeypots.

Nothing you use should ever open them. If a process does, you get an alert and see exactly which one it was.

## What it does

- **Typical honeypots** sit in `~/secrets` and `~/.ssh` from the start: age, TLS, SSH and GPG keys, an `.env`, npm, GitHub, AWS and Kubernetes credentials, an AI tool config, a wallet keystore and recovery phrase, Chrome and Firefox password files;
- **In case of unexpected access, copying, changing, renaming or deleting**, honeybait alerts you, giving the process's name, PID, path and signing details;
- **Apple System processes** are checked for Apple's signature to avoid false-positive alerts;
- **Trust** a process you expect, like your backup app, and its alerts stop.

## Get it

honeybait needs macOS 26 or later and a Mac with Apple silicon.

### Open **Terminal** and run:

```sh
curl -fsSL https://raw.githubusercontent.com/arsok/honeybait/master/scripts/install.sh | bash
```

Downloads and installs the latest release into Applications.

<details>
<summary><i>Other installation methods</i></summary>
<br>

**Manual installation (DMG):**
1. Download the latest [honeybait release](https://github.com/arsok/honeybait/releases/latest);
2. Open the DMG and drag honeybait to Applications;
3. Launch honeybait.

**Build from source (requires Xcode Command Line Tools):**

```sh
git clone https://github.com/arsok/honeybait.git
cd honeybait
bash scripts/local-build-and-install.sh
```

Builds honeybait and installs it into Applications.

If macOS blocks the first launch, open **System Settings → Privacy & Security** and click **Open Anyway**.
</details>

#### After launch:
1. Click **Enable Background Service** and enter your password;
2. Click **Allow** when macOS asks about network volume access;
3. Allow notifications, then click **Test Alert** to see one.

> [!TIP]
> honeybait monitors only while it's running. Turn on **Launch at Login** in the menu bar for continuous monitoring.

### Permissions

honeybait asks for these during setup:

- **Background Service** lets honeybait monitor your honeypots and see which process touches them;
- **Network Volumes** lets honeybait keep the honeypots in their own folder, apart from your files;
- **Notifications** are optional. They let alerts reach you while the window is closed;
- **Launch at Login** is optional and off by default.

Nothing leaves your Mac. honeybait has no account or analytics, and connects to the internet only to check GitHub for updates.

## Safety

- **Your files stay yours.** honeybait writes only its own honeypots and the two links to them, and only while monitoring is on. It never overwrites or moves a file it didn't create, and picks a free name when one is already in use;
- **Every honeypot is fake.** The keys are public test keys or random values.

## License

honeybait is licensed under the [Apache License 2.0](License).
