# CarPrivacy

A roothide tweak for iOS 16 (built for iPhone 14 Pro Max, iOS 16.5).

**Notification Privacy**
- Keeps notifications off the CarPlay screen, and asks iOS not to have Siri announce them in the car. They still arrive on your iPhone.
- Two modes: **Hide Chosen Apps**, or **Show Only Chosen Apps** (everything else is hidden).
- **Hide Previews on iPhone**: while the phone is in the car, the message text is hidden on the phone's own lock screen and banners too, for the same apps or for all apps.
- A **Control Center switch** turns Notification Privacy off and on (needs CCSupport; add "CarPrivacy" under Settings → Control Center).

**Auto Location Services**
- Location Services turn on when the phone connects to your car (CarPlay and/or the car's Bluetooth), and are handled when you leave according to the mode you choose:
  - **Restore Previous State** (default): turns them off only if they were off before you got in.
  - **Always Turn Off**
  - **Leave On**
- A disconnect delay (20 s by default) keeps a short Bluetooth drop from toggling anything.

**Per-Car Rules**
- Each car can have its own app list, mode, preview setting and location setting. Cars appear under **Per-Car Rules** after they connect once, or when picked under **Car Bluetooth Devices**. A car without its own rules uses the main settings.

Settings live in **Settings → CarPrivacy**.

## Install

Add the package source to Sileo or Zebra and install CarPrivacy from it; updates then arrive like any other package:

```
https://cobradarsh.github.io/CarPrivacy/
```

The same source carries CallHider and AMScreen. Individual `.deb` files are on the
[Releases page](https://github.com/cobradarsh/CarPrivacy/releases).

## Requirements on the phone

- A roothide jailbreak with SpringBoard tweak injection (roothide Dopamine). With roothide Bootstrap, turn on tweak injection for SpringBoard.
- **PreferenceLoader** and **AltList** (`com.opa334.altlist`). AltList provides the app picker.
- Optional: **CCSupport** (`com.opa334.ccsupport`) for the Control Center switch.

## Building on Windows (via WSL)

Theos doesn't run on Windows directly, so build inside WSL (Ubuntu).

1. Install Ubuntu from an **administrator** PowerShell window, then reboot if asked:
   ```
   wsl --install -d Ubuntu
   ```
2. Open Ubuntu and install the **roothide fork** of Theos. The normal Theos can't build roothide packages:
   ```bash
   bash -c "$(curl -fsSL https://raw.githubusercontent.com/roothide/theos/master/bin/install-theos)"
   ```
   Restart the Ubuntu shell afterwards so `$THEOS` is set. Check it with `echo $THEOS`.
3. Copy the project into your Linux home folder. Building from `/mnt/c/...` is slow and can break on file permissions.
   ```bash
   cp -r "/mnt/c/path/to/CarPrivacy" ~/CarPrivacy && cd ~/CarPrivacy
   ```
4. Build the package:
   ```bash
   make clean package FINALPACKAGE=1
   ```
   The `.deb` is written to `packages/`, e.g. `com.adarsh.carprivacy_1.0.0_iphoneos-arm64e.deb`.

## Installing

Send the `.deb` to your phone (AirDrop, iCloud Drive, etc.), open it in **Sileo** or **Filza**, install it, and respring.
If OpenSSH is installed on the phone, you can instead run `make do THEOS_DEVICE_IP=<phone-ip>`.

## Setup

1. **Settings → CarPrivacy → Car Bluetooth Devices:** turn on your car. If it isn't listed, type its name in **Names**.
2. Pick a **Car Screen** mode and the apps for it.
3. Choose a **When I Leave the Car** mode.

## Testing and troubleshooting

- **Simulate Car Connected** makes CarPrivacy behave as if the car just connected, so Location Services and phone previews can be tested without driving. Turn it off afterwards.
- **Show Status → Copy** reports what CarPrivacy sees:
  - **CarPlay screen hook** names the system class it attached to (`SBNotificationCarPlayDestination` on iOS 16.5). "not attached" means car-screen hiding cannot work.
  - **Last hidden from car screen** and **Last preview hidden on iPhone** show the latest notification each feature acted on.
  - **Last notification** shows how the most recent notification was routed.
- Live logs: on a Mac, open Console.app with the phone connected and filter for `CarPrivacy`.

## Known limitations

- **CarPlay vs. plain Bluetooth screens:** car-screen hiding filters the **CarPlay** screen. A car without CarPlay that shows messages over plain Bluetooth reads them through the Bluetooth Message Access Profile, which only carries SMS/iMessage and can't be filtered per app from SpringBoard. For those cars, use iOS's own per-car **Show Notifications** switch under Settings → Bluetooth → (i).
- **Updates through Sileo** appear when `Version` in `control` goes up; a rebuild with the same version number is not offered as an update.
- **Hidden previews stay hidden:** a notification that arrived while previews were hidden keeps showing as hidden after the drive, until you open its app.
- **Show Only Chosen Apps with nothing chosen** hides every app.
- The tweak uses private iOS APIs. Their names were checked against the iOS 16.5 (20F66) system files, and each one is looked up at runtime, so a missing one does nothing instead of crashing. How iOS reacts to them still needs a real drive to confirm; use the status screen above.

## Project layout

```
CarPrivacy/
├── Makefile, control, CarPrivacy.plist   tweak package (injects into SpringBoard only)
├── Tweak.x                               car detection, notification filtering, location toggling
├── Shared.h                              names shared by the tweak, Settings pane and switch
├── Headers/Private.h                     private iOS interfaces
├── carprivacyprefs/                      Settings pane (PreferenceLoader bundle)
│   ├── CPRootListController.m            main page + Status button
│   ├── CPDevicePickerController.m        paired-Bluetooth-device picker
│   ├── CPCarsController.m                per-car rules
│   └── Resources/Root.plist              main page layout
├── carprivacycc/                         Control Center switch (CCSupport module)
├── icons/                                icons for all three tweaks + the script that draws them
├── repo/                                 landing page and icon of the Sileo repo
└── .github/workflows/                    build.yml builds the .deb; repo.yml publishes the Sileo repo
```

To use your own package ID, replace `com.adarsh.carprivacy` everywhere it appears (in `control`, `Shared.h`, the `.m` files, and `Root.plist`).
