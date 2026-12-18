# Architecture decision: adopt LensLink's proven transport

Date: 2026-12-18

## Decision

QBT Camera will use the LensLink client/server architecture and OBSC v1 wire protocol as its transport foundation, rather than the earlier experimental QBTN protocol.

Upstream reference: https://github.com/MyNamesEMurray/LensLink
Protocol reference: https://github.com/MyNamesEMurray/LensLink/blob/main/docs/PROTOCOL.md
Architecture reference: https://github.com/MyNamesEMurray/LensLink/blob/main/docs/DEVELOPMENT.md

## Required architecture

- iOS app is the TCP listener on port 9979.
- Desktop receiver/plugin dials the phone over LAN or USB via Apple's usbmux/device service.
- Wire framing is the 20-byte OBSC v1 header, magic "OBSC", network byte order, monotonic nanosecond PTS, and a maximum 16 MiB payload.
- Packet types and semantics must match upstream: HELLO, VIDEO_CONFIG, VIDEO, PING, TIMESYNC_REQ/RESP, CONTROL, STATE, AUDIO, SCREEN_AUDIO, DIAG and REQUEST.
- Video access units are Annex B H.264 or HEVC; codec is negotiated/reported by VIDEO_CONFIG.
- PC decoding uses FFmpeg with platform GPU acceleration and a safe software fallback.
- Camera controls use the upstream JSON command vocabulary and state messages.
- USB uses Apple's device multiplexing service; it is not a separate incompatible packet protocol.

## Migration warning

The initial QBT prototype used a custom QBTN header, a different port, little-endian fields, and a phone-as-client TCP connection. That code is incompatible with LensLink and must not be treated as production transport. Replace it before end-to-end testing.

## Product integration

QBT-specific UI, product identity, diagnostics, presets and any independently implemented effects can be layered on top of the compatible transport. Preserve QBT's registered bundle identifier `com.qbt.camerastudio.P9Z5K52DB3` in the iOS target.

LensLink is GPL-2.0-or-later. Before copying or adapting its source code or distributing a combined derivative, retain copyright/license notices, mark modified files, include the license and satisfy GPL source-distribution requirements. A design-level implementation that does not copy protectable source still needs a clean-room review if licensing is a concern.

## Build and release expectations

- Windows deliverable should initially be an OBS plugin build/installer, not a pretend standalone webcam executable. OBS Virtual Camera can expose the source to other apps.
- iOS deliverable must be a device build, not merely an iOS Simulator build. Signing and provisioning are separate release requirements.
- CI must build and test both sides and publish artifacts only after successful jobs.
- Do not advertise 4K60 unless the selected iPhone camera format and encoder actually sustain it; report negotiated dimensions and measured frame rate.

## Current status

This document records the architecture correction. The existing experimental QBTN implementation has not yet been replaced with a complete OBSC-compatible iOS listener and desktop plugin. No production IPA or Windows installer is claimed.
