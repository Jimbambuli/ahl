# The files as they are: signed APKs and bionic's libraries among them
%global debug_package %{nil}
%global __os_install_post %{nil}
%global __provides_exclude_from ^%{_prefix}/lib/ahl/
%global __requires_exclude ^libvirglrenderer\\.so
%global _binary_payload w%{?ahl_level}%{!?ahl_level:19}T0.zstdio
%global android %{_sourcedir}/ahl-android-@AHL_VERSION@-%{_target_cpu}.tar.zst
%global ahl env @STATE@ PREFIX=%{_prefix} AHL_BASE=%{_builddir}/ahl-build AHL_LINUX_SOURCES=%{_sourcedir} DESTDIR=%{buildroot} bash runtime/make-ahl

Name: ahl
Version: @VERSION@
Release: 1%{?dist}
Summary: Android apps on the Linux desktop
License: GPL-3.0-or-later AND LGPL-2.0-or-later AND MIT
URL: https://github.com/Jimbambuli/ahl
@SOURCES@
ExclusiveArch: x86_64 aarch64
BuildRequires: @BUILD@
Requires: ahl-android = %{version}, @RUN@
Recommends: @WANTS@

%description
AHL runs AOSP's own services and apps without a virtual machine and without
root rights, each app in a sandbox and a window of its own.

%package android
# (the same on every Fedora)
Release: 1
Summary: Android apps on the Linux desktop: the Android half
License: GPL-3.0-or-later AND Apache-2.0 AND BSD-3-Clause AND MIT AND LGPL-2.1-or-later
AutoReqProv: no

%description android
The Android world with its WebView and AHL Settings, for the package ahl.
The licences of all its parts: %{_datadir}/licenses/io.github.Jimbambuli.AHL

%prep
%setup -q -n ahl

%build
# (Fedora's flags for Rust keep the debugging data for a package of their own, which there is none of)
export RUSTFLAGS="$RUSTFLAGS -Cdebuginfo=0 -Cstrip=symbols"
LDFLAGS="%{?build_ldflags} -s" CFLAGS="%{optflags}" %{ahl} linux %{?_smp_mflags}

%install
%{ahl} install %{android} android
%{ahl} install %{android} linux

%files
%dir %{_prefix}/lib/ahl
%{_prefix}/lib/ahl/{own,bin,venus,components.txt}
%{_bindir}/ahl
%{_datadir}/applications/*
%{_datadir}/icons/hicolor/*/apps/*
%{_datadir}/metainfo/*

%files android
%dir %{_prefix}/lib/ahl
%{_prefix}/lib/ahl/{broker,data,device,starter}
%{_datadir}/licenses/io.github.Jimbambuli.AHL
