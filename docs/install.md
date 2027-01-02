# Installing AHL

The packages bring AHL and all its updates with the system's own updates. The AppImage is one file that updates itself.
The steps are the same on a PC and on ARM, except for Arch Linux. [What your system has to have](requirements.md)

[Debian and Ubuntu](#debian-and-ubuntu) · [Fedora](#fedora) · [openSUSE Tumbleweed](#opensuse-tumbleweed) · [Arch Linux](#arch-linux) · [Alpine and postmarketOS](#alpine-and-postmarketos) · [The AppImage](#the-appimage) · [From the AppImage to a package](#from-the-appimage-to-a-package)

## Debian and Ubuntu

Debian 13, Ubuntu 24.04 and 26.04.

```
sudo wget -P /etc/apt/sources.list.d "https://jimbambuli.github.io/ahl/apt/$(. /etc/os-release; echo $ID$VERSION_ID)/ahl.sources"
sudo apt update
sudo apt install ahl
```

## Fedora

Fedora 45.

```
sudo curl -sSfo /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl https://jimbambuli.github.io/ahl/ahl.asc
sudo dnf config-manager addrepo --from-repofile=https://jimbambuli.github.io/ahl/rpm/fedora/ahl.repo
sudo dnf install ahl
```

dnf shows the key once and asks. It is `E3C9 F85D 7904 83B6 5E6A 921F 13D2 CA03 8CF2 670C`.

## openSUSE Tumbleweed

```
sudo curl -sSfo /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl --create-dirs https://jimbambuli.github.io/ahl/ahl.asc
sudo rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl
sudo zypper addrepo --refresh https://jimbambuli.github.io/ahl/rpm/tumbleweed/ahl.repo
sudo zypper install ahl
```

## Arch Linux

```
curl -sSf https://jimbambuli.github.io/ahl/ahl.asc | sudo pacman-key --add -
sudo pacman-key --lsign-key e3c9f85d790483b65e6a921f13d2ca038cf2670c
curl -sSf https://jimbambuli.github.io/ahl/arch/ahl.conf | sudo tee -a /etc/pacman.conf
sudo pacman -Syu ahl
```

On Arch Linux ARM the third line is another one:

```
curl -sSf https://jimbambuli.github.io/ahl/arch/ahl-aarch64.conf | sudo tee -a /etc/pacman.conf
```

Add a Vulkan driver for your graphics card and PipeWire yourself, if they are not there yet.

## Alpine and postmarketOS

Alpine 3.24 and postmarketOS edge.

```
doas wget -P /etc/apk/keys https://jimbambuli.github.io/ahl/apk/ahl.rsa.pub
echo "v3 https://jimbambuli.github.io/ahl/apk/alpine3.24" | doas tee -a /etc/apk/repositories
doas apk add -U ahl
```

Add a Vulkan driver for your graphics card and PipeWire yourself, if they are not there yet.

The same steps work on postmarketOS edge. Where `doas` is missing, use `sudo`.

## The AppImage

For other systems with glibc 2.39 or newer, or just to try AHL.

Download [`ahl-x86_64.AppImage`](https://github.com/Jimbambuli/ahl/releases/latest/download/ahl-x86_64.AppImage) for a PC or
[`ahl-aarch64.AppImage`](https://github.com/Jimbambuli/ahl/releases/latest/download/ahl-aarch64.AppImage) for ARM. Allow it to run in the
file manager (Properties) and double-click it, or for a PC:

```
chmod +x ahl-x86_64.AppImage
./ahl-x86_64.AppImage
```

It needs glibc 2.39 or newer and FUSE 3. On Ubuntu, AHL asks once for your password: Ubuntu lets only programs with a profile make
sandboxes. Updates come through AHL Settings, **Updates**: only what changed is downloaded.

## From the AppImage to a package

End AHL, install the package and delete the AppImage. Your apps and their data stay. In 2026.12.31-0003 the
menu entries of your apps still call the AppImage afterwards; this sets them right, the next version does it by itself:

```
sed -i -E 's|^Exec=("[^"]*\|[^ ]*)/ahl\.AppImage"?|Exec=/usr/bin/ahl|' ~/.local/share/applications/io.github.Jimbambuli.AHL.*.desktop
```

## Removing AHL

First `ahl --uninstall`, with `--purge` also your Android apps and their data: it takes AHL's entries out of your menu. Then remove the package `ahl` with your
system's package manager, or delete the AppImage. With the AppImage, AHL Settings has the same under Storage, "Remove AHL".
