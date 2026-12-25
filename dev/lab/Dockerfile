# The judge's environment: compiler, inspectors, pinned XSH pair and the donor mold built from its pinned commit.
# Build through dev/lab.sh, which passes the pins. Tool digests are locked in conformance/lab/ARCH.lock.
FROM rust:1-alpine@sha256:1906bb6dd3d6de828a5b0707f06fb35c1f1de4e79c3bceb0193df54e7caa6d32 AS donor
ARG DONOR_COMMIT
# The donor names the moving "stable" channel; this keeps the compiler at the image's version.
ENV RUSTUP_TOOLCHAIN=1.100.1
RUN apk add --no-cache build-base git
RUN git clone -q --filter=blob:none https://github.com/rui314/mold /mold \
 && git -C /mold checkout -q "$DONOR_COMMIT" \
 && cd /mold && cargo build -q --release --locked -p mold \
 && install -D -m 755 target/release/mold /opt/donor/mold && cp -r tests LICENSE /opt/donor/

FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
ARG XSH_URL XSH_SHA256 XSHT_URL XSHT_SHA256
RUN apk add --no-cache bash binutils clang coreutils curl diffutils file findutils g++ gawk gcc gdb grep lld llvm make musl-dev perl qemu-aarch64 qemu-x86_64 sed zlib-dev zstd-dev
# Static musl sysroots for both targets, so every ladder rung cross-builds on either host.
RUN set -eu; for arch in x86_64 aarch64; do \
      root=/opt/sysroot/$arch; mkdir -p "$root/etc/apk/keys"; \
      cp /usr/share/apk/keys/$arch/* "$root/etc/apk/keys/"; cp /etc/apk/repositories "$root/etc/apk/"; \
      apk --arch "$arch" --root "$root" --initdb --no-scripts --no-cache add musl-dev linux-headers libgcc-static; \
      test -s "$root/usr/lib/libc.a"; ln -s "$(ls -d /opt/sysroot/$arch/usr/lib/gcc/*/*)" "$root/gcc"; test -s "$root/gcc/libgcc.a"; done
RUN set -eu; mkdir -p /opt/xsh; \
    curl -fsSL -o /opt/xsh/xsh "$XSH_URL"; echo "$XSH_SHA256  /opt/xsh/xsh" | sha256sum -c -; \
    curl -fsSL -o /opt/xsh/xsht "$XSHT_URL"; echo "$XSHT_SHA256  /opt/xsh/xsht" | sha256sum -c -; \
    chmod 755 /opt/xsh/*
COPY --from=donor /opt/donor /opt/donor
ENV PATH=/opt/xsh:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
WORKDIR /xld
