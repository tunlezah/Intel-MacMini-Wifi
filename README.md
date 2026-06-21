# 🍎📡 mac-wifi-rescue — *Because your Mac deserves Wi-Fi, even after it eloped with Linux*

```
                      .:'
                  __ :'__         ┌─────────────────────────────┐
               .'`__`-'__``.      │  "It just works."           │
              :__________.-'      │       — not your Wi-Fi,      │
              :_________:         │         until now. 📶        │
               :_________`-;      └─────────────────────────────┘
                `.__.-.__.'
```

Two no-nonsense Bash scripts that drag Broadcom Wi-Fi on **Apple hardware** kicking and screaming into working order on Debian/Ubuntu. Because nothing says *"think different"* like a Mac that can't see a single network until you feed it the right driver. 🙃

Apple soldered a Broadcom chip into nearly everything — minis, MacBooks, iMacs, the trash-can Pro — and then handed Linux exactly **zero** working drivers out of the box. These scripts are the **core** of the fix. 🍏

---

## 🧃 The whole orchard, not just the minis

Apple's Broadcom Wi-Fi splits into **two distinct generations**, and each needs a totally different rescue plan. Pick your produce:

```
        🍏 THE BROADCOM BUNCH 🍏

   ┌──────────────────────────┬──────────────────────────┐
   │   THE "wl" CROWD         │   THE T2 GANG            │
   │   (pre-Apple-Silicon,    │   (2018+ Intel Macs      │
   │    proprietary wl)       │    with the T2 chip)     │
   ├──────────────────────────┼──────────────────────────┤
   │  BCM4360 / BCM4331       │  BCM4364 / BCM4377       │
   │  BCM43224 / BCM43225     │  BCM4378                 │
   │  BCM4313 / BCM4352       │                          │
   │  BCM43142                │  driver: brcmfmac        │
   │  driver: broadcom-sta    │  + Apple firmware 🔐     │
   ├──────────────────────────┼──────────────────────────┤
   │  🖥️  2011/2012/2014 mini  │  🖥️  2018 Mac mini        │
   │  💻  MacBook / Air / Pro  │  💻  MacBook Pro/Air '18+ │
   │  🖥️  iMac (Broadcom era)  │  🖥️  iMac / iMac Pro      │
   │  🗑️  Mac Pro (cheese-     │  🗑️  Mac Pro (2019)       │
   │      grater & trash-can) │                          │
   ├──────────────────────────┼──────────────────────────┤
   │  ▶  setup-broadcom-wifi  │  ▶  setup-t2-mac-wifi    │
   └──────────────────────────┴──────────────────────────┘
```

> 🍐 **Not sure which Mac you've got?** Just run `setup-t2-mac-wifi.sh` — if it sniffs out an old-school `wl` card, it politely **redirects you** to the other script. The scripts have each other's back, like a good bunch. 🤝

---

## 🍎 The two scripts

### 1. `setup-broadcom-wifi.sh` — *the OG, no-firmware-faff fix*

For the **classic** Macs (and any PC with these Broadcom chips, honestly) where the fruit of the matter is the **proprietary `wl` driver** from `broadcom-sta-dkms`. The open-source `b43`/`brcmsmac` drivers? They'll leave you `disconnected` and disappointed. This script gives them the boot. 🥾

**What it does, step by core-ple step:**
1. 🔍 **Preflight** — sniffs PCI IDs for a supported Broadcom card, checks for kernel headers & internet.
2. 📦 **Installs** `dkms`, `broadcom-sta-dkms`, `network-manager` + headers, then *verifies the `wl` module actually built* (no silent rot).
3. 🔄 **Hot-swaps modules live** — yanks the conflicting open-source drivers (`b43`, `bcma`, `brcmsmac`, `brcmfmac`, `ssb`…) and loads `wl`, **no reboot required**. 🍏✨
4. 📶 **Brings up** NetworkManager, finds your `wlpXsY` interface, un-`rfkill`s the radio.
5. 🔌 **Optionally connects** to your SSID.
6. ✅ **Verifies** driver-in-use + pings the world.

```bash
sudo ./setup-broadcom-wifi.sh                          # install driver, bring up Wi-Fi
sudo ./setup-broadcom-wifi.sh --ssid "MyNetwork"       # ...and connect (prompts for password)
sudo ./setup-broadcom-wifi.sh --ssid "Net" --password "hunter2"
sudo ./setup-broadcom-wifi.sh --dry-run                # all bark, no byte 🐕
```

---

### 2. `setup-t2-mac-wifi.sh` — *for the Macs with trust issues (and a T2 chip)* 🔐

The 2018-and-later Intel Macs ship a Broadcom **BCM4364/BCM4377** driven by the in-kernel `brcmfmac`. The catch? Apple's firmware + NVRAM is **not redistributable** — you have to *extract it from macOS itself*. The forbidden fruit, if you will. 🍎🚫

This script doesn't reinvent that wheel — it leans on the **official [t2linux](https://wiki.t2linux.org) firmware tool** (downloaded, hash-recorded, and sanity-checked before it runs). Trust, but verify. 🕵️

**What it does:**
1. 🔍 **Detects** your Mac model (DMI) + T2-era Wi-Fi PCI device — and **redirects** you to the `wl` script if you've actually got an old card.
2. 🧪 **Preflight** — confirms `brcmfmac` exists, and *warns* if your kernel lacks T2 patches (`apple-bce`). 🍏 *No T2 kernel = the Wi-Fi chip won't even show up — see [wiki.t2linux.org](https://wiki.t2linux.org).*
3. 🍯 **Acquires firmware** from local sources first (EFI → macOS partition), and only downloads a ~2GB+ macOS recovery image **if you opt in** with `--download-firmware`.
4. 🔄 **Reloads** `brcmfmac`, starts NetworkManager, finds the interface.
5. 🔌 **Optionally connects** + ✅ **verifies** firmware blobs, interface, and connectivity.

```bash
sudo ./setup-t2-mac-wifi.sh                       # detect + use local firmware (EFI/macOS)
sudo ./setup-t2-mac-wifi.sh --download-firmware   # allow fetching macOS recovery (~2GB+) 📥
sudo ./setup-t2-mac-wifi.sh --method get_from_efi # force a specific firmware source
sudo ./setup-t2-mac-wifi.sh --ssid "MyNetwork"    # ...and connect
sudo ./setup-t2-mac-wifi.sh --dry-run             # peek, don't poke 👀
```

---

## 🍴 Requirements (the prereqs you can't skip)

| 🍏 | Requirement |
|----|-------------|
| 🐧 | **Debian / Ubuntu** (uses `apt-get`). Tested on Ubuntu 26.04 LTS, kernel 7.0.x. |
| 🔑 | **Root** — run with `sudo`. |
| 🌐 | **A working internet connection** to download packages — *plug in ethernet first!* 🔌 (Chicken, meet egg. 🥚🐔) |
| 🧰 | `lspci` (`pciutils`). The scripts will nag you if it's missing. |
| 🍎 | For T2 Macs: a **T2-patched kernel** so the Wi-Fi hardware even enumerates. |

---

## 🍏 Why two scripts? An ode to Apple's ✨ consistency ✨

> Same vendor. Same "Broadcom Wi-Fi." Two completely incompatible driver stacks, one of which requires smuggling firmware out of macOS like contraband. 🍎🕶️
>
> *That's not a bug, that's a feature.* — probably someone in Cupertino

So we made **one script per generation**, each safe, idempotent-ish, with a `--dry-run`, colored output, real error traps, and the good manners to point you at its sibling when you pick wrong. No bad apples here. 🍎💚

---

## 🛟 When the bytes hit the fan

- **`wl` won't load?** → `dmesg | grep wl`, then `rfkill list`. A reboot applies the blacklist if a live swap was stubborn.
- **No interface appears (T2)?** → `sudo journalctl -k --grep=brcmfmac`. Usually means a missing T2 kernel.
- **Firmware extraction failed (T2)?** → no macOS partition handy? Re-run with `--download-firmware`. Still stuck? → [t2linux Wi-Fi guide](https://wiki.t2linux.org/guides/wifi-bluetooth/).
- **Connected but no ping?** → if ethernet's plugged in, that's just routing being routing. Unplug it and test. 🔌➡️🚫

---

```
   📶  May your packets flow freely and your apple never bruise.  🍎
       Happy hacking, you magnificent fruit-flinging penguin. 🐧🍏
```

*Built with ☕, `set -Eeuo pipefail`, and a healthy disrespect for soldered Wi-Fi cards.*
