# openSUSE Booth Kiosk

![booth-setup](./booth-setup.jpg)

This repository contains the sources of an openSUSE kiosk for booths at
conferences.

**Why?** Mainly to have a good starting point for potential users to try out
openSUSE and have something tangible to showcase, especially all aspects of
openSUSE.

**What does it do?** The kiosk consists of two parts:
1. a touchscreen showing a distro selection screen
2. a big screen with a mouse and keyboard attached to it, that shows the
   distribution that was selected in a full screen VM


## Requirements

To have this demo at a booth, you need a x86_64 machine with enough punch to run
an openSUSE VM smoothly and about 100GB free disk space in total. Additionally,
you need:
- a touchscreen, ideally with a kick stand. I got the EVICIV Portable Monitor
  Touchscreen 15.6", but probably any standard touchscreen should work
- a bigger screen to show the VMs, Full HD is enough (resolution is clamped at
  that anyway)
- a keyboard and a mouse
- the mini PC

The demo has been tested on openSUSE MicroOS, but it should work on pretty much
any distribution. All that you need is `seatd` and `podman`, run the setup
script from [deploy](./deploy/setup-host.sh) which will setup the `booth.service`
for you and you're set. By default it pulls the bundled kiosk lineup
(Tumbleweed GNOME, Leap KDE Plasma, Leap XFCE, and Leap Micro Server), and the
kiosk can be customized through `/etc/booth/distros.toml`.


For a local desktop preview, run the one-command setup script from a Wayland
session:

```bash
./setup-kiosk.sh
```

It prepares the local virtualenv, builds the container, ensures the four kiosk
images are available under `build/images/`, and starts the nested two-output
preview. To restart only the preview after setup has completed:

```bash
./run-kiosk.sh
```

To copy the built container and VM images to a USB disk and restore them on
another machine:

```bash
# on the source machine
./backup-kiosk.sh /media/usb/booth-backup

# after cloning the repo on the target machine
./restore-kiosk.sh /media/usb/booth-backup
./run-kiosk.sh
```

## Architecture

![architecture](./architecture.svg)

The whole demo system runs in a container, getting hardware access via the
`seatd` socket and udev. The main process in there is a python based supervisor
that handles all the processes:
- webserver serving the distro selector + API
- sway setup & lifecycle handling
- VM handling

VM disks are stored directly on the host.


## Touchscreen UI

The touchscreen window shows a full screen Firefox running in kiosk mode
displaying the controller web interface:

![webui](./webui.png)

The webpage is designed to be touch friendly, follows the general openSUSE color
theme and works without internet access. It is served by the controller process
running in the background.


## Demo

You can find a short video below:
![demo](./opensuse-kiosk-demo.webm)


## Contributing

Please open an issue first before going ahead and sending a PR, unless it is a
trivial bugfix.
