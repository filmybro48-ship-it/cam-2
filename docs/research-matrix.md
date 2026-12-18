# Open-source feature research (initial 10-project comparison)

This matrix records advertised capabilities from project documentation, not independent benchmark results. Licenses must be rechecked at the exact commit before incorporating any code. The clean-room implementation currently reuses no third-party source.

| Project | Useful documented features | Platform / limits to account for |
|---|---|---|
| [Tethercam](https://github.com/duhbinci/tethercam) | Native iOS app, USB-first, optional paired Wi-Fi, hardware encode/decode, Windows virtual camera | Beta; GPL-3.0; reported tested 1080p30/60 and 4K30, not proof of 4K60 |
| [iPhone Webcam](https://github.com/liamniou/iphone-webcam) | Wi-Fi, 4K30/1080p60, auto framing, retouch, GPU decode, reconnect | Windows 11 x64/ARM64; Apache-2.0 |
| [iMirror](https://github.com/Nikoxx99/iMirror) | QR pairing, local WebRTC, no cloud video, shared-memory bridge, Windows virtual camera | Phone browser capture; not native AVFoundation app |
| [PhoneCam](https://github.com/cagribatuhansen/phonecam) | WebRTC, PIN/QR pairing, HMAC challenge, replay protection, adaptive quality, reconnect, audio | Cross-platform phone support; latency claims are design goals |
| [OpenCam](https://github.com/peptise/OpenCam) | Physical lenses, device-derived formats, manual exposure/focus/WB, zoom, H.264/HEVC negotiation, Bonjour, reconnect | iOS + Windows; inspect implementation and license before reuse |
| [CamSync](https://github.com/ramsforge/CamSync) | Binary low-overhead transport, H.264/HEVC, USB/Wi-Fi, virtual camera and audio | Verify code maturity and exact license before reuse |
| [Mobcam](https://github.com/eerimoq/mobcam) | Low-latency USB workflow, OBS plugin, virtual camera | Depends on Moblin; virtual camera implementation is Linux-oriented |
| [LensBridge](https://github.com/Abhi190702/lensbridge) | Local-first QR pairing, desktop approval, WebRTC, native Windows camera output | Early-stage project; inspect maturity and licensing |
| [OBS iOS Camera Source](https://github.com/wtsnz/obs-ios-camera-source) | USB iPhone capture integrated into OBS | OBS plugin workflow, not a standalone general Windows app |
| [DroidVideo](https://github.com/devkos1/droidvideo) | USB/Wi-Fi/hotspot, 4K30/1080p60, audio, OBS plugin, DirectShow and virtual camera | MIT advertised; much of the phone-side workflow is browser-based for iOS |

## Engineering conclusions

- Use one framing/protocol layer across USB and Wi-Fi; transport must not alter media semantics.
- Implement pairing/authentication and replay protection before exposing control commands.
- Use device-reported capture formats and explicit H.264/HEVC negotiation.
- Keep a standalone Windows camera output; OBS integration is optional, not required.
- Separate native depth, Vision segmentation, and any Apple Cinematic recording/depth metadata path. They are not equivalent effects.
- Keep a fallback still/colour frame for the virtual camera when disconnected.
