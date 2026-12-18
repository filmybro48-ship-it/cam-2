# QBT Camera wire protocol v1

All multi-byte integers are little-endian. A connection begins with a JSON `hello` message from each peer. Video/audio data is not accepted until `hello` and `configure` negotiation succeeds.

## Frame header (24 bytes)

| Offset | Size | Field |
|---:|---:|---|
| 0 | 4 | ASCII `QBTN` |
| 4 | 1 | protocol major (`1`) |
| 5 | 1 | packet type |
| 6 | 2 | flags |
| 8 | 4 | payload length |
| 12 | 8 | presentation timestamp in microseconds |
| 20 | 4 | monotonically increasing sequence number |

Packet types: `1=control JSON`, `2=video access unit`, `3=audio packet`, `4=depth auxiliary`, `5=keepalive`, `6=ack`, `7=error`.

Maximum payload: 16 MiB. Implementations must reject invalid magic/version/type, truncated headers, oversized payloads, and sequence regressions (except wraparound handling). Do not allocate based on an unchecked payload length.

## Control messages

`hello`: `{ "type":"hello", "protocolMajor":1, "protocolMinor":0, "role":"phone|desktop", "deviceId":"...", "codecs":["h264","hevc"], "transports":["usb","wifi"] }`

`capabilities`: reports only real device capabilities. Fields include `video.formats[]` (width, height, minFps, maxFps, pixelFormat, lensId, depthAvailable), `codecs[]`, `audio.sampleRates[]`, `controls[]`, and `effects[]`.

`configure`: selects a single supported format, codec, audio configuration, transport and effects location. Both sides return `configureAck` with the selected values. A mismatch is a hard negotiation failure, not a silent fallback.

`setControl`: `{ "type":"setControl", "requestId":N, "name":"zoom|lens|focus|exposure|whiteBalance|torch|orientation", "value":... }`

`controlResult`: reports applied value, actual value and error. The phone is authoritative for hardware controls.

`stats`: frame counters, actual capture/encode/decode fps, bitrate, dropped frames, RTT, queue depth, thermal state and codec.

## Transport

- Wi-Fi: authenticated local-network session with pairing; use TLS 1.3 or an equivalent authenticated channel.
- USB: a byte-stream adapter (usbmux/Apple device transport) feeding the exact same frame parser.
- No Bluetooth video path.
- Reconnect resumes with a fresh `hello` and full capability/configuration negotiation.

## Timing

PTS is monotonic microseconds from the phone capture clock. Audio timestamps use the same monotonic timebase. The desktop maintains an offset estimate and never derives fps from nominal configuration; it measures delivered timestamps.
