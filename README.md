# QBT Camera Next

A clean-room iPhone-to-Windows camera system. This repository is a new implementation; it does not copy source files from `qbt-studio/qbt-camera` or third-party projects.

## Components

- `ios/QBTCameraNext/`: Swift capture/transport application core (iOS 18+ baseline).
- `windows/core/`: portable C++20 protocol and stream core.
- `windows/app/`: Windows host application integration point.
- `protocol/`: canonical wire contract and capability schema.
- `docs/`: architecture, feature provenance, and build/test notes.

## Design rules

1. The protocol is authoritative. Neither endpoint invents private message fields.
2. A capability is enabled only after both endpoints advertise support.
3. The phone reports the actual active capture format; the PC never labels an interpolated stream as native 60 fps.
4. Codec negotiation is explicit. HEVC is never silently relabeled as H.264 or vice versa.
5. Capture, encode, transport, decode, effects, and virtual-camera output are separate stages with bounded queues.
6. USB and Wi-Fi carry the same framed payloads and control messages.
7. No cloud relay, analytics, or recording by default.

## Current status

This is the first implementation increment: shared protocol contract, Swift packet codec, C++ packet codec, and protocol tests. It is not yet a complete iOS application or Windows virtual-camera driver. IPA requires macOS/Xcode and signing; the Windows release requires a Windows build environment and Media Foundation virtual-camera registration/testing.
