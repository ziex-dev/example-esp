# Ziex on ESP32-C3

A [ziex](https://github.com/ziex-dev/ziex) app served by an ESP32-C3, on
[esp](https://github.com/ziex-dev/esp): live chip stats over a WebSocket, and Wi-Fi
setup as a captive portal.

## Board

```bash
zig build esp -- flash
```

On first boot the board opens the **Ziex Setup** network to choose a Wi-Fi network,
then answers as http://esp.ziex.local/.

## QEMU

Runs in Espressif's QEMU, on http://localhost:8080/:

```bash
docker build -t example-esp .
docker run --rm -it -p 8080:80 example-esp
```
