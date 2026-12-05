# Tapas — autofocus

**Status:** WORKING · continuous autofocus runs inside the software ISP; the
rear main camera focuses itself, and the lens position survives between
applications

| | |
|---|---|
| Actuator | Giantec GT9764 voice coil |
| I2C | CCI0, 7-bit `0x0c` |
| Driver | `dw9719` in DW9800K mode, `compatible = "giantec,gt9764", "dongwoon,dw9800k"` |
| Supply | `cam_vaf_2p8`, a `regulator-fixed` on TLMM 101 at 2.8 V |
| Control | `V4L2_CID_FOCUS_ABSOLUTE`, 0–1023 |
| Consumer | `Af` algorithm in libcamera 0.7.2's soft IPA |

## The kernel side works

- `focus_absolute` moves the lens: writing 64/255/256/512/1023 puts
  0x0040/0x00ff/0x0100/0x0200/0x03ff into the DAC.
- Sharpness changes with position on a real frame (centre gradient metric
  11.31 at one end, 6.37 at the other).
- The lens is parked at DAC 367 after probe, the value the vendor module
  declares as its initial code, so a session that never touches focus still
  produces a usable picture.

Two vendor details had to be reproduced: the actuator needs `0x02 = 0x02`,
`0x06 = 0x40` and `0x07 = 0x67` at power-up, and the position is a single
16-bit write to `0x03`. `dw9768` clears `0x02` and puts the part to sleep, so
`dw9719` is the correct driver even though the part is in the dw9768 family.

## Autofocus above the kernel

libcamera 0.7.2 as shipped has no AF in the software ISP. This project carries
two patches in `sources/patches/libcamera/` and installs the result as Debian
packages at version `0.7.2-1`, held with `apt-mark hold`:

- **`libcamera-0.7.2-autofocus.patch`** — the patchwork series 6375 *Autofocus
  basics for software ISP*, plus what the series leaves out. The series adds a
  `variance` field to `SwIspStats` and never fills it ("this commit is
  preparatory"), so the hill-climbing algorithm compares zero with zero and the
  lens never moves. The patch computes the variance from the 64-bin luma
  histogram the software ISP already builds, which costs no per-pixel work.
- **`libcamera-0.7.2-egl-debayer-crop.patch`** — centre-crop in the GPU
  debayer. Without it a 16:9 or portrait request from a 4:3 sensor cropped from
  the origin instead of the centre, and the picture was visibly offset to one
  side.

### How it behaves

- Statistics come out every fourth frame and the search ignores the first few,
  so a full acquisition takes at least ~40 frames. `cam --capture=60` is enough.
- The search covers ±20 % of the current position rather than the whole range,
  and needs three consecutive out-of-focus frames before it restarts, so it
  does not hunt on a flat scene.
- The IPA runs in its own process per stream, so nothing survives between
  applications in memory. The last good position is written to
  `/tmp/.libcamera-af-focus` and read back at the start of the next stream.
- `bms`-style dashboards aside, the observable is `focus_absolute` on the VCM
  subdev plus the `Focus stats:` lines at `LIBCAMERA_LOG_LEVELS=IPASoftIspAf:0`.

### Turning it off

`s5kjn1.yaml` (the rear main camera's tuning file, shipped by the **device
package**) turns the algorithm on with one line:

```
algorithms:
  - BlackLevel:
  - Af:            # comment this out to disable
  - Awb:
```

It must sit before `Awb:` and after `BlackLevel:`'s block — `BlackLevel` owns
sub-keys (`blackLevel`, `blackLevelGain`) and an entry inserted directly after
it captures them. No reboot is needed; the file is read when a stream starts.
`sources/tools/af-toggle.sh` does the edit (`status|on|off|restart`).

Disabling matters because two writers fight otherwise: the algorithm and any
manual tool (`cameractrl`, `v4l2-ctl`) both write `focus_absolute`.

## Applications

| Application | Path to libcamera | Autofocus |
|---|---|---|
| GNOME Camera (`gnome-snapshot`) | PipeWire camera portal → `libspa-0.2-libcamera` → `libcamera.so.0.7` | yes |
| Kamoso (GStreamer) | `libcamerasrc` → `libcamera.so.0.7` | yes, but its own camera manager competes with WirePlumber for `/dev/media0` |
| `cam` (libcamera-tools) | direct | yes, good for measuring |
| Megapixels | raw V4L2 / media-request, no libcamera | no |
| cameractrl | raw V4L2 `VIDIOC_S_CTRL` | no — it *is* the manual focus UI |

WirePlumber holds `/dev/media0` and `/dev/video0` while a portal application is
open, so run `cam` with every camera application closed (or
`systemctl --user stop wireplumber`), otherwise it reports no cameras.

## Known limits

- Only the rear main camera has an actuator; the front and ultra-wide modules
  have nothing to move, and the `Af` entry does nothing for them.
- The variance is histogram-derived, so its magnitude is not calibrated. The
  hill-climbing only needs the ordering, but the "is it still focused" test
  needed its threshold raised (0.5 → 0.75) to stop restarting on noise.
- Nothing in the portal forwards AF controls to the application, so there is no
  way for an app to say "focus here". It is continuous AF only.
