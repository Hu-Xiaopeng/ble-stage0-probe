# Stage 0 BLE probe (iOS)

Minimal iOS app used only for the one-tap-transfer Stage 0 gate. It exposes a
dedicated GATT service so stale clients that know the old XingheBridge UUID
cannot interfere with the suspension test.

For the free developer profile used by the test phone, this probe temporarily
uses the existing `com.example.xinghebridge` App ID and build number 55 so it
replaces the installed bridge instead of consuming a fourth app slot. Restore
the bridge build after the gate.

- Service: `6F4E9A20-5D7B-4F0B-9A8C-3C2E1F8B7A10`
- Characteristic: `6F4E9A21-5D7B-4F0B-9A8C-3C2E1F8B7A10`
- Write: `0x01` + little-endian `uint32` sequence
- Background mode: `bluetooth-peripheral`
- Logs: `[STAGE0P]` through `Logger.notice`

The public repository is a build transport only; it contains no XingheBridge
product code.
