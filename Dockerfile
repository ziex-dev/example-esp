FROM alpine:3.24.4 AS build

ARG ZIG_VER=0.17.0
RUN wget https://ziglang.org/download/${ZIG_VER}/zig-$(uname -m)-linux-${ZIG_VER}.tar.xz && \
    tar -xf zig-*.tar.xz && \
    rm zig-*.tar.xz && \
    mv zig-*/ /opt/zig && \
    ln -s /opt/zig/zig /usr/local/bin/zig

WORKDIR /build

COPY build.zig build.zig.zon ./
RUN zig build --fetch

COPY app/ ./app/
RUN zig build -Dqemu

FROM debian:bookworm-slim
ARG QEMU_RELEASE=esp-develop-9.2.2-20261109
ARG QEMU_VERSION=esp_develop_9.2.2_20261109
RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates curl xz-utils libpixman-1-0 libsdl2-2.0-0 libslirp0 && \
    curl -fsSL https://github.com/espressif/qemu/releases/download/${QEMU_RELEASE}/qemu-riscv32-softmmu-${QEMU_VERSION}-$(uname -m)-linux-gnu.tar.xz | tar -xJ -C /opt && \
    apt-get purge -y curl xz-utils && apt-get autoremove -y && \
    rm -rf /var/lib/apt/lists/*
COPY --from=build /build/zig-out/firmware/ziex_esp32_c3-flash.bin /firmware/flash.bin
EXPOSE 80
CMD ["/opt/qemu/bin/qemu-system-riscv32", "-nographic", "-icount", "3", "-machine", "esp32c3", \
     "-drive", "file=/firmware/flash.bin,if=mtd,format=raw", \
     "-nic", "user,model=open_eth,hostfwd=tcp::80-:80"]
