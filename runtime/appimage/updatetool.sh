# updatetool.sh: (sdk.sh, in the SDK, the sources in /app/src) AppImageUpdate's appimageupdatetool (broker/update.sh) into /app/bin, one program with all its libraries in it.
# The project's own release has a curl and an OpenSSL without maintenance; the SDK's libraries need a newer glibc than AHL. Only glibc, zlib and gpg are the system's
set -e
cd /app/src; U=/app/u L=/app/licenses/appimageupdate; mkdir -p $U $L
export PATH=$U/bin:$PATH PKG_CONFIG_PATH=$U/lib/pkgconfig CFLAGS="-O2 -fPIC -ffunction-sections -fdata-sections"; J=-j$(nproc)
one() { local d; d=$(echo /app/src/$1-[0-9]*); [ -d $d ] && echo $d; }
text() { local n=$1; shift; cat "$@" > $L/$n; }

# GnuPG's libraries: gpgme runs the system's gpg, zsync2 has its checksums from libgcrypt
gnu() { local d; d=$(one $1); shift; (cd $d; ./configure --prefix=$U --libdir=$U/lib --disable-shared --enable-static --disable-doc --with-libgpg-error-prefix=$U "$@"; make $J; make install); }
gnu libgpg-error --disable-nls --disable-languages --disable-tests
gnu libassuan
gnu libgcrypt --enable-ciphers=aes --enable-pubkey-ciphers=ecc --enable-digests="md5 sha1 sha256 sha512 sha3 blake2"
gnu gpgme --with-libassuan-prefix=$U --enable-languages= --disable-gpg-test --disable-gpgconf-test --disable-gpgsm-test --disable-g13-test
for l in libgpg-error libassuan; do text $l $(one $l)/COPYING.LIB; done; text libgcrypt $(one libgcrypt)/{COPYING.LIB,LICENSES}; text gpgme $(one gpgme)/{COPYING.LESSER,LICENSES}

# OpenSSL and curl: HTTP and HTTPS as a client, TLS 1.2 and 1.3. No configuration of the system's OpenSSL, which may be another version's
(cd $(one openssl); ./Configure --prefix=$U --libdir=lib no-shared no-module no-engine no-legacy no-autoload-config no-apps no-docs no-tests no-async no-comp no-ssl3 no-tls1 no-tls1_1 no-dtls no-quic \
  no-cmp no-cms no-ts no-srp no-rfc3779 no-ml-dsa no-slh-dsa no-aria no-bf no-camellia no-cast no-idea no-md4 no-mdc2 no-rc2 no-rc4 no-rmd160 no-seed no-sm2 no-sm3 no-sm4 no-whirlpool $CFLAGS
  make $J build_libs; make install_dev)
text openssl $(one openssl)/LICENSE.txt
(cd $(one curl); ./configure --prefix=$U --disable-shared --enable-static --with-openssl=$U --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt --without-ca-path --enable-threaded-resolver --disable-docs --disable-manual \
  --disable-{alt-svc,dict,file,ftp,gopher,hsts,imap,ipfs,kerberos-auth,ldap,ldaps,mqtt,negotiate-auth,netrc,ntlm,pop3,rtsp,smb,smtp,telnet,tftp,tls-srp,websockets} \
  --without-{brotli,libgsasl,libidn2,libpsl,librtmp,libssh2,nghttp2,nghttp3,ngtcp2,zlib,zstd}
  make $J -C lib; make -C lib install; make -C include install; make install-pkgconfigDATA)
text curl $(one curl)/COPYING

# the tool and what it is made of, without its build system, which fetches them from the network
A=$(one AppImageUpdate) Z=$(one zsync2) C=$(one cpr) E=$(echo /app/src/libappimage-*) G=$(one argagg); O=/app/src/tool; mkdir -p $O/inc/cpr
patch -d $A -p1 < /app/appimageupdate-signatures.diff
v=${C##*-}; IFS=. read -r a b c <<< $v
sed "s/\${cpr_VERSION}/$v/; s/\${cpr_VERSION_MAJOR}/$a/; s/\${cpr_VERSION_MINOR}/$b/; s/\${cpr_VERSION_PATCH}/$c/; s/\${cpr_VERSION_NUM}/$(printf 0x%02x%02x%02x $a $b $c)/" $C/cmake/cprver.h.in > $O/inc/cpr/cprver.h
printf '#define CPR_EXPORT\n#define CPR_NO_EXPORT\n#define CPR_DEPRECATED\n' > $O/inc/cpr/cprexport.h
sed "s/@PROJECT_NAME@/zsync2/; s/@VERSION@/${Z#*-}/; s/@[A-Z_]*@//" $Z/src/config.h.in > $O/inc/config.h
D="-D_FILE_OFFSET_BITS=64 -DLARGEFILE_SOURCE -DAPPIMAGEUPDATE_UNIX -DAPPIMAGEUPDATE_LINUX -DHAVE_LIBCURL=1 -DAPPIMAGEUPDATE_VERSION=\"${A#*-}\" -DAPPIMAGEUPDATE_GIT_COMMIT=\"release\" -DBUILD_NUMBER=\"AHL\" -DBUILD_DATE=\"\""
for h in INTTYPES_H MEMORY_H STDINT_H STDLIB_H STRINGS_H SYS_STAT_H SYS_TYPES_H UNISTD_H TIME_H FSEEKO GETADDRINFO MEMCPY MKSTEMP PREAD PWRITE; do D+=" -DHAVE_$h=1"; done
I="-I$O/inc -I$C/include -I$Z/include -I$Z/lib -I$Z/lib/libzsync -I$Z/lib/librcksum -I$A/include -I$A/src -I$E/include -I$G/include -I/app/src/json/include -I$U/include"
# zsync has an inflate of its own, for its map of a compressed file; hidden, so that the system's zlib, which reads .gz files here, keeps to its own
n=0; for f in $Z/lib/zlib/{inflate,adler32,inftrees,zutil,crc32}.c $Z/lib/librcksum/{rsum,hash,state,range,md4}.c $Z/lib/libzsync/{zsync,zmap,sha1}.c $Z/src/legacy_{http,progress}.c $E/src/libappimage_shared/elf.c \
  $Z/src/{zsclient,zsmake,zsutil}.cpp $(ls $C/cpr/*.cpp | grep -v threadpool_boost) $A/src/{signing,updateinformation,updater,util,cli}/*.cpp; do n=$((n + 1))
  case $f in */lib/zlib/*) echo "gcc -std=gnu99 -fvisibility=hidden";; *libzsync/*) echo "gcc -std=gnu99 -D_GNU_SOURCE -D_XOPEN_SOURCE -Wno-error=incompatible-pointer-types";; *.c) echo "gcc -std=gnu99 -D_GNU_SOURCE";; *) echo "g++ -std=c++17";; esac | tr '\n' ' '; echo "$CFLAGS -w $D $I -c $f -o $O/$n.o"
done | sed 's/"/\\"/g' | xargs -P $(nproc) -d '\n' -n1 sh -ec
g++ -o /app/bin/appimageupdatetool $O/*.o -static-libstdc++ -static-libgcc -Wl,--gc-sections,--as-needed -L$U/lib -lcurl -lssl -lcrypto -lgpgme -lassuan -lgcrypt -lgpg-error -lz -pthread
/app/bin/appimageupdatetool --version
text AppImageUpdate $A/LICENSE.txt; text zsync2 $Z/COPYING; text cpr $C/LICENSE; text libappimage $E/LICENSE; text argagg $G/LICENSE; text json /app/src/json/LICENSE.MIT; text zlib $Z/lib/zlib/README
