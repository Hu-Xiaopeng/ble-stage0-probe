# Stage 0 BLE probe (iOS)

Minimal iOS app used only for the one-tap-transfer Stage 0 gate. It exposes a
dedicated GATT service so stale clients that know the old XingheBridge UUID
cannot interfere with the suspension test.

- Service: `6F4E9A20-5D7B-4F0B-9A8C-3C2E1F8B7A10`
- Characteristic: `6F4E9A21-5D7B-4F0B-9A8C-3C2E1F8B7A10`
- Write: `0x01` + little-endian `uint32` sequence
- Background mode: `bluetooth-peripheral`
- Logs: `[STAGE0P]` through `Logger.notice`

The public repository is a build transport only; it contains no XingheBridge
product code.
