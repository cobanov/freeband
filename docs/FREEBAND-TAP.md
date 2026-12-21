# Freeband Tap on Smart Band 10 Pro

## Transfer contract

[CODE] The existing BLE V2 session, framing and identity probe are described in README.md and implemented in ios/Freeband/Band/MiProtocol.swift:9-96,653-670. See docs/CAPABILITIES.md:636-688 for the original packet survey. The following file references use AstroBox-NG-Module-Pb at 03a9201 (protos/xiaomi/) and AstroBox-NG-Module-Core at 4bb246d (src/device/xiaomi/).

- [CODE] Request 4/0 lists faces. Field 6 contains field 1, then repeated field 1 with ID in string field 1. For 4/4 put prepare info in 6.6 with string ID (1), size (2) and version (3). Check either 6.5 or 6.9.2 for zero, plus the returned ID and slice hint in 6.9.1 and 6.9.4 when present. 4/5 returns 6.7 with ID (1) and result (2). Codes 2 and 3 indicate success. See wear.proto:34-77, wear_watch_face.proto:8-32,78-88,114-149 and components/install.rs:60-73,521-543. Use the actual little-endian 32-bit version at byte 4, including zero (resutils.rs:183-202 and components/install.rs:226-231).
- [CODE] 22/0 in field 24.1 asks to transfer a face (type 16 in field 1), file MD5 (2), raw byte count (3). Response 24.2 carries file MD5, status, compression, resume, max length in fields 1-5. 22/1 may interrupt. See wear_mass.proto:7-48, components/mass.rs:340-375,485-545. Use 4096 only when neither prepare specifies a positive length. Reject compression or resume.
- [CODE] Frame the raw bytes with 00 10, the 16-byte file MD5, raw size LE32 and a trailing CRC32 LE32 over header plus file. Each V2 payload starts with 02 01, total LE16, one-based index LE16. Account for these six bytes in each negotiated slice. See packet/mass.rs:12-35,82-110, packet/v2/layer2.rs:12,48 and components/mass.rs:588-610,686-704. ACKs are cumulative. NACK specifies the first missing sequence. See docs/CAPABILITIES.md:655-661 and MiProtocol.swift:30-41.
- [UNVERIFIED] Use a small bounded window on the existing write-without-response queue. Require a fresh identity response (M2552B1, 3.201.026). Restrict uploads to the bundled file, face ID 167287612. Check the installed list first. Never remove or activate other faces. Show success only on a matching install response or an existing matching list entry.
- [UNVERIFIED] On the device, verify both preparation replies, the negotiated size, ACK pacing through wraparound, a matching result and opening the counter. Confirm a separate native launch after the user opts in on the band. An iPhone upload alone cannot confirm either runtime.

The prototype resources are derived from m0tral/MiWatchNativeApps (7d04483) and hassan-xsf/band-face-pack (07be26b). See the Tap notices distributed with the app. No personal records, band identifiers or credentials are bundled.

## Device results

[MEASURED] 2026-12-21, Xiaomi Smart Band 10 Pro Global M2552B1, firmware 3.201.026, Freeband 0.5.3 (121). After the in-place update and the direct install workflow, the owner confirmed that Freeband Tap appeared on the band and the +1 control incremented the counter. This confirms execution of the interactive Lua face. No per-packet trace was collected. The phone had synced successfully using its existing pairing without Mi Fitness. This test does not establish RPK support, iPhone-to-app messaging or a persistent native installation.

[MEASURED] In the same session, after the optional on-watch confirmation, the owner separately opened Freeband Tap **from the band’s application menu** and confirmed +1 worked there too. This tests the ARM C/LVGL application independently of the Lua counter. The menu entry is designed to last until a band restart. No reboot or persistence test was performed.
