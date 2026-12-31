# The files as they are, the same on every distribution: signed APKs and bionic's libraries among them
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _binary_payload w%{?ahl_level}%{!?ahl_level:19}T0.zstdio

Name: @NAME@
Version: @VERSION@
Release: 1
Summary: @SUMMARY@
License: @LICENSE@
URL: https://github.com/Jimbambuli/ahl
@SOURCES@
ExclusiveArch: x86_64 aarch64
AutoReqProv: no
@DEPENDS@
Conflicts: ahl-android < @WHOLE@
@OLD@

%description
A part of AHL, for the package ahl. The licences of all parts:
%{_datadir}/licenses/io.github.Jimbambuli.AHL

%install
mkdir -p %{buildroot}%{_prefix}
zstd -dc < %{SOURCE0} | tar -x -C %{buildroot}%{_prefix} --no-same-owner
# (the directories below AHL's own, which several of its packages have)
zstd -dc < %{SOURCE0} | tar -t | sed -nE '/^(lib|share|share\/licenses)\/$/d; s|^(.*)/$|%dir "%{_prefix}/\1"|p; t; s|.*|"%{_prefix}/&"|p' > part.files

%files -f part.files
