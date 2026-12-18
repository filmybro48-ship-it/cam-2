#pragma once
#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <span>
#include <vector>

namespace qbt {
inline constexpr std::size_t kHeaderSize = 24;
inline constexpr std::uint32_t kMaxPayload = 16u * 1024u * 1024u;
inline constexpr std::uint8_t kProtocolMajor = 1;

enum class PacketType : std::uint8_t { Control=1, Video=2, Audio=3, Depth=4, Keepalive=5, Ack=6, Error=7 };
struct PacketView { PacketType type; std::uint16_t flags; std::uint64_t pts_us; std::uint32_t sequence; std::span<const std::byte> payload; };
enum class ParseError { None, TruncatedHeader, BadMagic, UnsupportedVersion, InvalidType, OversizedPayload, TruncatedPayload };
struct ParseResult { ParseError error; PacketView packet; std::size_t consumed; };

inline std::uint16_t read16(const std::byte* p) { return std::uint16_t(std::to_integer<unsigned char>(p[0])) | (std::uint16_t(std::to_integer<unsigned char>(p[1])) << 8); }
inline std::uint32_t read32(const std::byte* p) { return std::uint32_t(read16(p)) | (std::uint32_t(read16(p+2)) << 16); }
inline std::uint64_t read64(const std::byte* p) { return std::uint64_t(read32(p)) | (std::uint64_t(read32(p+4)) << 32); }
inline void write16(std::byte* p, std::uint16_t v) { p[0]=std::byte(v); p[1]=std::byte(v>>8); }
inline void write32(std::byte* p, std::uint32_t v) { write16(p,std::uint16_t(v)); write16(p+2,std::uint16_t(v>>16)); }
inline void write64(std::byte* p, std::uint64_t v) { write32(p,std::uint32_t(v)); write32(p+4,std::uint32_t(v>>32)); }

inline ParseResult parse(std::span<const std::byte> bytes) {
    if (bytes.size() < kHeaderSize) return {ParseError::TruncatedHeader, {}, 0};
    if (bytes[0]!=std::byte{'Q'} || bytes[1]!=std::byte{'B'} || bytes[2]!=std::byte{'T'} || bytes[3]!=std::byte{'N'}) return {ParseError::BadMagic,{},0};
    if (std::to_integer<std::uint8_t>(bytes[4]) != kProtocolMajor) return {ParseError::UnsupportedVersion,{},0};
    const auto rawType=std::to_integer<std::uint8_t>(bytes[5]);
    if (rawType<1 || rawType>7) return {ParseError::InvalidType,{},0};
    const auto length=read32(bytes.data()+8);
    if (length>kMaxPayload) return {ParseError::OversizedPayload,{},0};
    if (bytes.size()<kHeaderSize+length) return {ParseError::TruncatedPayload,{},0};
    PacketView p{static_cast<PacketType>(rawType),read16(bytes.data()+6),read64(bytes.data()+12),read32(bytes.data()+20),bytes.subspan(kHeaderSize,length)};
    return {ParseError::None,p,kHeaderSize+length};
}
inline std::vector<std::byte> encode(PacketType type, std::uint16_t flags, std::uint64_t pts, std::uint32_t sequence, std::span<const std::byte> payload) {
    if (payload.size()>kMaxPayload) return {};
    std::vector<std::byte> out(kHeaderSize+payload.size());
    out[0]=std::byte{'Q'}; out[1]=std::byte{'B'}; out[2]=std::byte{'T'}; out[3]=std::byte{'N'};
    out[4]=std::byte{kProtocolMajor}; out[5]=std::byte{static_cast<std::uint8_t>(type)};
    write16(out.data()+6,flags); write32(out.data()+8,static_cast<std::uint32_t>(payload.size()));
    write64(out.data()+12,pts); write32(out.data()+20,sequence);
    std::copy(payload.begin(),payload.end(),out.begin()+kHeaderSize);
    return out;
}
}
