# tapas-mainline-project

Everything needed to run mainline Linux on the **Xiaomi Redmi Note 12 4G**
(codename **tapas**), apart from the kernel itself.

The kernel lives in its own tree: branch `sm6225` of
[onurbbr/linux](https://github.com/onurbbr/linux), based on Linux v7.3.

This repository holds the packaging scripts, the firmware staging tree and the
device integration files (ALSA UCM, udev rules, systemd drop-ins, docs).

---

## Device

| | |
|---|---|
| Marketing name | Xiaomi Redmi Note 12 4G |
| Model number | 23021RAAEG |
| Codename | `tapas` |
| SoC | Qualcomm Snapdragon 685 (SM6225, "Khaje") |
| SoC ID | `518` |
| DT `msm-id` | `<518 0x10000>` |
| DT `board-id` | `<0x20022 0>` |
| DT compatible | `xiaomi,tapas`, `qcom,sm6225` |
| Vendor hardware platform | `IDP` (debugfs `hardware_platform = 34`) |
| Bootloader | U-Boot, booting Debian from SD card |
| Storage layout | slot A = Android, slot B = Linux on SD card |

### Hardware

| Block | Part | Notes |
|---|---|---|
| Display | Xiaomi M7 38 0C 0A, 1080x2400 AMOLED | DSI, reset on TLMM 82 |
| Touchscreen | Focaltech FT3518/FT3519 | I2C 0x38, `edt-ft5x06` driver, AVDD switch on TLMM 36 |
| Audio codec | Qualcomm WCD9370 | SoundWire, RX/TX macros on LPASS |
| Speaker amp | Awinic AW87XXX | I2C 0x59, ACF firmware blob |
| Charger | TI BQ25890 (PN = 1 variant) | I2C 0x6a, reports detected USB type |
| USB-C PD | Richtek RT1711H | I2C 0x4e |
| Fuel gauge | SM5602 | I2C 0x71 |
| Charge pump | Southchip SC8551 | divider charger, I2C 0x66 |
| Battery auth | Maxim DS28E16 | 1-Wire on TLMM 108 |
| Camera PMIC | Willsemi WL2866D | I2C 0x28, enable on TLMM 26 |
| Vibration | PM6125 GPIO 8 | via `gpio-vibrator` |
| Storage | UFS | QMP UFS PHY |
| Wi-Fi/BT | WCN3950 (FastConnect 6100) | ath10k + `qca` BT firmware |

Cameras (four, all on CCI; the fitted module depends on the production batch):

| Role | Sensors seen in the field | CCI | CSIPHY | MCLK | Reset |
|---|---|---|---|---|---|
| Rear main | S5KJN1 | 0 | 0 | MCLK0 | TLMM 18 |
| Front | S5K3L6 / OV13B10 | 1 | 2 | MCLK1 | TLMM 24 |
| Rear ultra | OV08D10 | 1 | 1 | MCLK2 | TLMM 19 |
| Rear macro | GC02M1 / OV2680 / HI259 | 0 | 1 | MCLK3 | TLMM 68 |

Sensors are **not** on the AP's I2C/SPI. Their drivers live inside the ADSP
firmware as part of the Snapdragon Sensor Core; Linux only boots the ADSP,
maps `msm/adsp/sensor_pd` and talks QMI to service 400 over QRTR, with
`hexagonrpcd` providing the DSP's file access.

| Sensor | Part | Type |
|---|---|---|
| Accelerometer / gyro | Bosch BMI3x0 | SSC I2C bus 2, 0x68 |
| Magnetometer | QMC630x | SSC I2C bus 2, 0x2c |
| ALS / proximity | AMS TMD2755 | SSC I2C bus 1, 0x39 |
| SAR | Semtech SX932x | SSC I2C bus 1, 0x28 |

Note: the bus numbers above are the **DSP's own** I2C controllers, not the AP's
QUP instances.

---

## Repository layout

```
build.sh                  one entry point: deps, kernel, debs, image, clean
scripts/build-kernel.sh   fetches and builds the kernel, writes staging/kernel/out
scripts/build-debs.sh     the package builder
scripts/build-image.sh    image builder

staging/firmware/         install tree, copied verbatim into firmware-xiaomi-sm6225
  usr/lib/firmware/         ADSP/CDSP/modem, zap, IPA, ath10k, qca, venus, tplg
  hexagonrpcd.tar           Snapdragon Sensor Core payload (acdb, dsp,
                            sensors, socinfo); unpacked into
                            usr/share/qcom/sm6225/Xiaomi/tapas at package
                            time, the archive itself is never installed

staging/device/           install tree, copied verbatim into device-xiaomi-sm6225
  usr/lib/udev/hwdb.d/61-gmobile-sm6225.hwdb
  usr/lib/udev/rules.d/60-tapas-iosched.rules
  usr/lib/udev/rules.d/70-tapas-camera.rules
  usr/lib/udev/rules.d/70-tapas-ufs.rules
  usr/lib/udev/rules.d/99-tapas-sensors.rules
  usr/lib/systemd/system/hexagonrpcd.service.d/tapas.conf
  usr/lib/systemd/system/iio-sensor-proxy.service.d/tapas.conf
  usr/lib/systemd/system/sensor-stack-ready.service
  usr/lib/systemd/system/greetd.service.d/sensor-stack-ready.conf
  usr/lib/systemd/system/graphical.target.wants/sensor-stack-ready.service
  usr/lib/systemd/system/sim-hotplug.service
  usr/lib/systemd/system/multi-user.target.wants/sim-hotplug.service
  usr/share/alsa/ucm2/Qualcomm/sm6225/tapas/
  usr/share/alsa/ucm2/conf.d/sm6225/Xiaomi-Redmi-Note-12.conf
  etc/machine-info
  usr/share/u-boot-menu/conf.d/sm6225.conf
  usr/share/libcamera/ipa/simple/s5kjn1.yaml, ov08d10.yaml, s5k3l6.yaml

docs/                     one document per subsystem, with the detail
  README.md               index: one row per subsystem, with its status
  status.md               kernel trees, hardware tested, firmware notes
  audio.md  camera.md  video-decode.md
  proximity.md  voice-call.md  camera-macro.md  autofocus.md

sources/forensics/        vendor device trees, decompiled once and kept here
  merged-fdt.dts          the merged Tapas DT, 16 098 lines
  tapas-overlay.dts       the Tapas overlay, 3 533 lines
  base-soc.dts            the base Khaje/SM6225 SoC DT
```

`staging/kernel/linux/`, `staging/kernel/out/`, `debs/` and `images/` are
**not** tracked; see `.gitignore`. `staging/kernel/.gitkeep` is, so the
directory exists in a fresh checkout.

`staging/kernel/linux/` is a clone of the kernel repository and
`staging/kernel/out/` holds what `build-debs.sh` packages. Both are written by
`scripts/build-kernel.sh`:

```
staging/kernel/
  .gitkeep
  linux/      clone of sm6225-mainline/kernels/linux, on the requested branch
  out/        Image, the board DTBs, sm6225_defconfig, modules.tar.gz
```

---

## Building an image

```
sudo ./build.sh deps                             # build-essential, cross gcc, libssl/libelf,
                                                 # dpkg-dev, debootstrap, qemu-user binfmt
./build.sh kernel                                # clone/fetch, build, write staging/kernel/out
./build.sh debs                                  # packages only, no root needed
sudo ./build.sh image                            # image only
sudo ./build.sh all                              # deps -> kernel -> debs -> image
./build.sh clean                                 # drop debs, image and staging/kernel/out
```

`kernel` and `deps` are new; `all` used to mean `debs -> image` and now runs
all four stages in order. The kernel stage takes `--kernel-branch NAME`
(default `sm6225-tapas`) and `--kernel-source URL`, checks that the branch
exists before fetching anything, deletes the clone when the repository
changes (never while it is dirty) and keeps `staging/kernel/linux/out` so a
second run only compiles what changed. Run it again after switching branches
and it starts from scratch, because the objects belong to the branch that was
just left.

The account created inside the image is `user` with password `0000` unless
`--user` / `--password` say otherwise; the same value can be given to the image
stage on its own as `TAPAS_USER` and `TAPAS_PASSWORD`. The account is always
created with uid 1000, so the seat, `/run/user/1000` and the udev rules are
unaffected by the name. The password is written through `chpasswd` from a
temporary file, so it never appears in `ps`.

Each stage removes the products it is about to write before it starts: the
`debs` stage clears `debs/*.deb` and any `staging/pkg-*` trees, the `image`
stage clears `debian.img` and `debian-sparse.img`. This is what keeps a rebuilt
kernel from being mixed with packages or an image from the previous one —
`build-image.sh` installs every `.deb` it finds in `debs/`, so a stale kernel
package there would be installed alongside the new one. `./build.sh clean`
does both without building anything, and refuses to delete an image that is
still attached to a loop device or whose `mnt/` is mounted.

`staging/kernel/out/`, `staging/firmware/` and `staging/device/` are inputs to
the `debs` stage: `staging/kernel/out/` holds the `Image`, the DTBs for both
board ids, `sm6225_defconfig` and `modules.tar.gz` of the kernel being packaged.
`staging/kernel/out/` is the one input a stage rewrites — `build.sh clean`
empties it and the `kernel` stage refills it.

---

## Packages built

| Package | Contents |
|---|---|
| `firmware-xiaomi-sm6225` | the whole `staging/firmware/usr` tree, the sensor payload unpacked from `hexagonrpcd.tar`, an initramfs hook |
| `device-xiaomi-sm6225` | UCM profiles, libcamera tuning, udev rules, sensor drop-ins, wakeup key policy, boot menu config |
| `linux-image-sm6225` | `Image`, both board DTBs, config, initramfs |
| `linux-modules-sm6225` | kernel modules |

`firmware-xiaomi-sm6225` depends on `qrtr-tools`, `rmtfs`, `tqftpserv`,
`protection-domain-mapper` and `libssc2`.
`device-xiaomi-sm6225` depends on `alsa-ucm-conf`, `fake-hwclock`,
`hexagonrpcd`, `iio-sensor-proxy`, `libcamera-ipa`, `libcamera0.7`,
`qcom-phone-utils`, `u-boot-menu` and the three packages above.

### Building

```
bash scripts/build-debs.sh all        # or: kernel | modules | image | firmware | device
```

Output lands in `debs/`.

---

## Firmware layout and hexagonrpcd

`hexagonrpcd` builds a virtual filesystem for the DSP from a prefix directory
(`-R`, or the `hexagonrpcd_fw_dir` environment variable). Debian's wrapper
defaults to `/var/lib/droid-juicer/sensors`, so a drop-in points it at
`/usr/share/qcom/sm6225/Xiaomi/tapas` (`hexagonrpcd-tapas.conf`).

The mapping, per the `hexagonrpcd` man page:

| hexagonrpcd | Android source |
|---|---|
| `acdb` | `/vendor/etc/acdbdata` |
| `dsp` | `/vendor/dsp` |
| `sensors/config` | `/vendor/etc/sensors/config` |
| `sensors/registry` | `/mnt/vendor/persist/sensors/registry/registry` |
| `sensors/sns_reg.conf` | `/vendor/etc/sensors/sns_reg_config` |
| `socinfo` | `/sys/devices/soc0` |

The vendor component **must** be capitalised `Xiaomi`; `hexagonrpcd` derives the
path from the first word of `/proc/device-tree/model`.

`acdb`, `sns_reg_config` and `registry` are mandatory for the virtual
filesystem. `sns_reg.conf` must **not** contain
`property=ro.boot.hwname=...` -- there is no Android property service on
Debian, and the DSP asserts if it cannot resolve it.

---

## Working around the sensor boot race

`iio-sensor-proxy` probes sensors exactly once at startup and never retries.
`hexagonrpcd` starts much later, so the proxy must be ordered after it:

```ini
[Unit]
Wants=hexagonrpcd.service
After=hexagonrpcd.service

[Service]
ExecStartPre=/bin/sleep 5
```

This is shipped as `iio-sensor-proxy-tapas.conf`. Without the `sleep 5` the two
start ~10 ms apart and proximity is lost for the whole session.

A fixed sleep is only a guess, though, and the proxy can still get its single
discovery pass in while the DSP is setting up. When that happens it keeps a
partial sensor set for the whole session, and phosh builds its rotation
manager and ambient brightness handler from that partial answer -- so rotation
and automatic brightness are there on one boot and missing on the next.

`sensor-stack-ready.service` closes that hole. It is a oneshot unit ordered
`Before=graphical.target` and pulled in by `graphical.target.wants/`; the wait
loop is written inline in its `ExecStart=`, so aside from the unit itself the
package ships no helper script. Ordering
alone is not enough, though: `graphical.target` wants `greetd.service`
directly, so both jobs start side by side and the target is only "reached"
once they have finished. The greeter therefore gets its own drop-in,
`greetd.service.d/sensor-stack-ready.conf`, that orders it behind the gate. The script behind it waits for the
proxy to report both `HasAccelerometer` and `HasAmbientLight` on the system
bus, restarting `iio-sensor-proxy` (which re-runs its discovery pass) when
either is missing, up to six times. It gives up after that and lets the boot
continue, so a board with a dead sensor stack still comes up, just without
rotation and automatic brightness.

### Keeping the modem alive across a SIM swap

The modem will not report a card to ModemManager on its own: the AP has to
open a UIM provisioning session first. `qcom-phone-utils` ships
`qcom-modem-setup`, which does exactly that, but it runs once at boot. Pull
the card and put it back and the modem keeps answering "GW primary session
index unknown", ModemManager parks itself at `failed`/`sim-missing`, and
nothing re-opens the session until the next reboot or a manual
`qcom-modem-setup`.

`sim-hotplug.service` closes that gap. It does not poll: it runs
`qmicli --uim-monitor-slot-status`, which blocks on the QMI channel and wakes
only when the modem sends a slot status indication, so the unit costs no
measurable CPU while idle. When an indication reports a card as present the
unit checks whether a provisioning session exists and, if not, runs
`qcom-modem-setup` again; ModemManager then recovers by itself. If it has
already given up and stopped probing, the unit restarts it as a fallback.
The link in `multi-user.target.wants/` starts the unit on every boot, since
the very first card insertion after a boot needs it just as much.

### Storage scheduler

The root filesystem lives on an SD card or on UFS, both slow enough that the
default `mq-deadline` scheduler lets one long sequential write hold the medium
and stall everything else for seconds at a time. `60-tapas-iosched.rules`
switches those disks to BFQ, which gives each process its own share instead of
serving them first-come. It changes nothing for a single stream - read and
write throughput stay where they were - and only the fairness between them.

---

## Status

See `docs/README.md` for the per-topic detail and `docs/status.md` for the
long version. Short version:

| Topic | Status |
|---|---|
| Boot, display, touch, UFS, haptics, charging | working |
| Audio playback | working: speaker, headphones on jack, earpiece |
| Microphone | working: handset and top mic together, headset boom on jack |
| Sensors: accelerometer, ambient light, compass | working |
| Camera | rear main, front and ultra wide capture RAW frames |
| Camera lens | `focus_absolute` moves the lens; no autofocus in userspace |
| Video decode | working: H.264, HEVC and VP9 through iris |
| Proximity | visible, but never reports `NEAR` |
| Rear macro camera | sensor probes, no frames |
| Voice call | parked; the DSP rejects the voice graph |

Two kernel trees exist. `Kernels/linux-7.4`, branch `sm6225-tapas`, based on
v7.4-rc1, is the one to work on from now on; everything above was last
measured with a 7.3 image, and the 7.4 tree builds but has not been installed
on the device yet. `Kernels/linux-7.3`, branch `sm6225`, is frozen.

Haptics are binary on/off: the enable GPIO is the only control, both in the
vendor driver and in `gpio-vibrator`, so there is no amplitude modulation to
port.

---

## Firmware and calibration data

`staging/firmware/` contains blobs extracted from the device's own vendor
partition (ADSP/CDSP/modem firmware, DSP libraries, ACDB calibration databases,
SSC registry). They are redistributed here only to make this specific device
work, and remain the property of their respective owners.
