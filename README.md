# QBT Camera

QBT Camera is being rebuilt on the open-source LensLink camera transport and OBS receiver.

- iOS app: AVFoundation capture, VideoToolbox H.264/HEVC encoding, TCP listener.
- Windows: OBS Studio plugin receiver with FFmpeg decode, Wi-Fi and USB transport.
- Wire protocol: LensLink OBSC protocol (TCP port 9979).
- Existing QBT app bundle identifier is preserved: `com.qbt.camerastudio.P9Z5K52DB3`.

## Build outputs

Run **Actions → QBT Camera builds → Run workflow**.

- `QBT-Camera-unsigned-IPA`: unsigned device IPA; sideload and re-sign with Sideloadly/AltStore and your Apple ID.
- `QBT-Camera-Windows-OBS-Plugin`: Windows OBS plugin installer and ZIP. This is an OBS plugin, not a standalone virtual-camera EXE. Use OBS Virtual Camera to expose the source to other desktop apps.

The actual upstream source is pinned as a Git submodule at `vendor/LensLink`. Initialize it with `git clone --recurse-submodules`.

## Third-party source and license

LensLink by MyNamesEMurray is GPL-2.0-or-later. Its license and attribution are included in the submodule. Modifications and redistribution must comply with GPL-2.0-or-later, including providing corresponding source and preserving notices.

Upstream: https://github.com/MyNamesEMurray/LensLink
