# BlueZ BLE Keyboard Reconnect & Realtek RTL8852BU Stability Fix

A source patch for **BlueZ 5.85** (`profiles/input/hog-lib.c`) plus Linux kernel/udev/BlueZ configuration fixes for **BLE HID-over-GATT (HoG) keyboards** (tested with **Dell WK717** `413c:2114` on **Ubuntu 26.04**, Linux `7.0.0-48-generic`, and **Realtek RTL8852BU** `0bda:4853`).

## Symptoms Solved

1. **Keyboard connects in Bluetooth settings (`Connected: true`), but typing does nothing (`ServicesResolved: false`, no `/dev/uhid` input device).**
2. **After a sudden disconnect, you have to "Forget / Remove" the keyboard and re-pair it from scratch** for it to work again.
3. **`bluetoothd` / kernel logs show:**
   - `profiles/input/hog-lib.c:report_map_read_cb() Report Map read failed: Request attribute has encountered an unlikely error`
   - `Disconnecting failed: already disconnected`
   - `Failed to connect: org.bluez.Error.Failed le-connection-abort-by-local`
   - `Bluetooth: hci0: unexpected SMP command 0x0b`

---

## Root Cause Analysis

### 1. BlueZ HoG Bug (`profiles/input/hog-lib.c`)
In BlueZ `profiles/input/hog-lib.c`:
- `read_report_map()` sets `hog->report_map_id` and returns early if `hog->report_map_id != 0`:
  ```c
  if (!hog->report_map_attr || bt_uhid_created(hog->uhid) ||
          hog->report_map_id)
      return;
  ```
- If the initial Report Map GATT read fails (`status != 0`) inside `report_map_read_cb()`, or is cancelled during `bt_hog_detach()`, **`hog->report_map_id` was never reset to `0`**.
- On every subsequent reconnect, `bt_hog_attach()` calls `read_report_map()`, sees `hog->report_map_id != 0`, and returns early forever without creating the UHID device—until you restart `bluetoothd` or Forget & re-pair the device.

**The Fix:**
1. **`patches/fix-hog-report-map-id-reset.patch`:** Reset `hog->report_map_id = 0;` after `remove_gatt_req(req, status);` in `report_map_read_cb()` and after `queue_remove_all(hog->gatt_op, ...);` in `bt_hog_detach()`.
2. **`patches/fix-le-autoconnect-attach-att.patch`:** When kernel-side LE auto-connect (`MGMT_OP_ADD_DEVICE` `0x02`) establishes a link (`device_add_connection()`), if the listening `gatt-database` ATT socket does not attach before the kernel's 2-second `HCI_DISCONN_TIMEOUT` (leaving `Connected: true`, `ServicesResolved: false`, and disconnecting in a loop), call `device_connect_le(dev)` to immediately open ATT with `BT_IO_SEC_MEDIUM` and trigger LE encryption.

### 2. Realtek RTL8852BU (`0bda:4853`) Power Management & BLE Timeouts
- `btusb` enables USB autosuspend (`enable_autosuspend=Y`) and sets `power/control=auto` with a 2-second timeout on `0bda:4853`, causing idle BLE links to drop.
- Default BLE `ConnectionSupervisionTimeout` is too tight for battery-saving BLE keyboards sharing a Wi-Fi/BT combo antenna.
- **Note:** Do **not** enable `FastConnectable = true` on Realtek RTL8852BU; `bluetoothd` logs `Failed to set mode: Failed (0x03)`.

---

## Repository Contents

```text
├── configs/
│   ├── 50-bluetooth-realtek-no-autosuspend.rules  # udev rule for Realtek 0bda:4853
│   ├── bluetooth-input.conf.example               # /etc/bluetooth/input.conf settings
│   ├── bluetooth-main.conf.example                # /etc/bluetooth/main.conf settings
│   └── btusb.conf                                 # /etc/modprobe.d/btusb.conf
├── patches/
│   ├── fix-hog-report-map-id-reset.patch          # BlueZ 5.85 HoG patch
│   └── fix-le-autoconnect-attach-att.patch        # BlueZ 5.85 LE auto-connect ATT patch
├── scripts/
│   └── apply-system-configs.sh                    # Applies modprobe, udev, and BlueZ configs
├── LICENSE
└── README.md
```

---

## Installation

### Step 1: Apply System & Driver Configurations

```bash
chmod +x scripts/apply-system-configs.sh
sudo ./scripts/apply-system-configs.sh
```

Reboot (or reload `btusb`) so `options btusb enable_autosuspend=0` takes effect.

### Step 2: Build & Install Patched BlueZ `.deb` (Ubuntu / Debian)

1. Enable `deb-src` or download the `bluez` source package for your release, then install build dependencies:
   ```bash
   sudo apt update
   sudo apt install -y \
     debhelper dh-sequence-installsysusers bison check flex \
     libasound2-dev libdbus-1-dev libdw-dev libebook1.2-dev \
     libell-dev libglib2.0-dev libical-dev libjson-c-dev \
     libreadline-dev libudev-dev python3-docutils systemd-dev
   ```

2. Apply both patches in `patches/` (`fix-hog-report-map-id-reset.patch` and `fix-le-autoconnect-attach-att.patch`) to the `bluez` source tree (e.g., add them to `debian/patches/series` and run `patch -p1 < ...`), bump `debian/changelog`, and build:
   ```bash
   dpkg-buildpackage -us -uc -b -j$(nproc)
   ```
   *(If `dpkg-shlibdeps` fails on an unrelated local library such as `f3d`'s `/lib/libjson-c.so.5`, add `override_dh_shlibdeps:` with `dh_shlibdeps -- --ignore-missing-info` in `debian/rules`.)*

3. Install the built `.deb` packages and restart Bluetooth:
   ```bash
   sudo dpkg -i ../bluez_*.deb ../bluez-cups_*.deb ../bluez-obexd_*.deb ../libbluetooth3_*.deb
   sudo systemctl restart bluetooth
   ```

4. *(Optional)* Prevent `apt upgrade` from overwriting your patched package until upstream ships the fix:
   ```bash
   sudo apt-mark hold bluez bluez-cups bluez-obexd libbluetooth3
   ```

---

## Verification

Check that the USB adapter autosuspend is disabled, the keyboard's GATT services are resolved, and the HID device is attached:

```bash
# 1. Verify btusb autosuspend is disabled (should output N)
cat /sys/module/btusb/parameters/enable_autosuspend

# 2. Verify BlueZ device state (both Connected and ServicesResolved should be true)
busctl introspect org.bluez /org/bluez/hci0/dev_XX_XX_XX_XX_XX_XX | grep -E 'Connected|ServicesResolved'

# 3. Verify kernel HID device is attached
ls -la /sys/bus/hid/devices/

# 4. Check bluetoothd logs for errors
journalctl -b -u bluetooth --no-pager | tail -n 30
```

## Troubleshooting

- **Keyboard shows `Connected: true` and `ServicesResolved: false` (no typing), while `sudo btmgmt con` is empty:**
  `bluetoothd` can hold a stale `Connected` state after a sudden link drop. Clear it and wake/power-cycle the keyboard:
  ```bash
  bluetoothctl disconnect <KEYBOARD_MAC>
  # Power-cycle the keyboard (OFF -> ON) or press its Bluetooth channel button
  ```
- **Still failing to pair or `unexpected SMP command 0x0b` in `dmesg`:**
  Perform a clean unpair so old bonding keys are removed from both Linux and the keyboard:
  ```bash
  bluetoothctl remove <KEYBOARD_MAC>
  # Put the keyboard into pairing mode, then:
  bluetoothctl scan on
  bluetoothctl pair <KEYBOARD_MAC>
  bluetoothctl trust <KEYBOARD_MAC>
  bluetoothctl connect <KEYBOARD_MAC>
  ```

## License

This project is licensed under the **GNU General Public License v2.0** (`GPL-2.0`) — see [LICENSE](LICENSE).
