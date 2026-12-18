#include "../core/qbt_packet.hpp"
#include <cassert>
#include <cstddef>
#include <vector>
int main() {
    using namespace qbt;
    const std::array<std::byte,4> payload{std::byte{1},std::byte{2},std::byte{3},std::byte{4}};
    auto wire=encode(PacketType::Video,0x12,987654321,42,payload);
    auto parsed=parse(wire);
    assert(parsed.error==ParseError::None && parsed.consumed==wire.size());
    assert(parsed.packet.type==PacketType::Video && parsed.packet.flags==0x12);
    assert(parsed.packet.pts_us==987654321 && parsed.packet.sequence==42);
    assert(parsed.packet.payload.size()==payload.size());
    assert(parse(std::span<const std::byte>(wire.data(),10)).error==ParseError::TruncatedHeader);
    wire[0]=std::byte{'X'};
    assert(parse(wire).error==ParseError::BadMagic);
}
