%global debug_package %{nil}
%global __provides_exclude_from ^%{_prefix}/lib/ahl/
%global __requires_exclude ^libvirglrenderer\\.so
%global _binary_payload w%{?ahl_level}%{!?ahl_level:19}T0.zstdio
%global ahl env @STATE@ PREFIX=%{_prefix} AHL_BASE=%{_builddir}/ahl-build AHL_LINUX_SOURCES=%{_sourcedir} DESTDIR=%{buildroot} bash runtime/make-ahl

Name: ahl
Version: @VERSION@
Release: 1%{?dist}
Summary: Android apps on the Linux desktop
License: GPL-3.0-or-later
URL: https://github.com/Jimbambuli/ahl
@SOURCES@
ExclusiveArch: x86_64 aarch64
BuildRequires: @BUILD@
Requires: ahl-linux = %{version}, @CORE@, @PARTS@

%description
AHL runs AOSP's own services and apps without a virtual machine and without
root rights, each app in a sandbox and a window of its own. This package
brings its parts and has no files itself.

%package linux
Summary: Android apps on the Linux desktop: the programs for this system
License: GPL-3.0-or-later AND LGPL-2.0-or-later AND MIT
Requires: @CORE@, @RUN@
Recommends: @WANTS@
Conflicts: ahl < @WHOLE@

%description linux
AHL's own programs, built for this system, for the package ahl.

%prep
%setup -q -n ahl

%build
# (Fedora's flags for Rust keep the debugging data for a package of their own, which there is none of)
export RUSTFLAGS="$RUSTFLAGS -Cdebuginfo=0 -Cstrip=symbols"
LDFLAGS="%{?build_ldflags} -s" CFLAGS="%{optflags}" %{ahl} linux %{?_smp_mflags}

%install
%{ahl} install linux

%files

%files linux
%dir %{_prefix}/lib/ahl
%{_prefix}/lib/ahl/{own,bin,venus,components.txt}
%{_bindir}/ahl
%{_datadir}/applications/*
%{_datadir}/icons/hicolor/*/apps/*
%{_datadir}/metainfo/*
