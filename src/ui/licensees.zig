//! Who published a game, by the licensee code in its header. Only the UI needs their names.
//! From Pan Docs' tables, which have the old codes from
//! https://raw.githubusercontent.com/gb-archive/salvage/master/txt-files/gbrom.txt

const std = @import("std");

const Licensee = @import("../cart.zig").CartHeader.Licensee;

/// The publisher's name, null for a code Pan Docs doesn't know
pub fn name(licensee: Licensee) ?[]const u8 {
    return switch (licensee) {
        .new => |code| new_codes.get(code),
        .old => |code| old_codes[code],
    };
}

/// https://gbdev.io/pandocs/The_Cartridge_Header.html#01440145--new-licensee-code
const new_codes: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "00", "None" },
    .{ "01", "Nintendo Research & Development 1" },
    .{ "08", "Capcom" },
    .{ "13", "EA (Electronic Arts)" },
    .{ "18", "Hudson Soft" },
    .{ "19", "B-AI" },
    .{ "20", "KSS" },
    .{ "22", "Planning Office WADA" },
    .{ "24", "PCM Complete" },
    .{ "25", "San-X" },
    .{ "28", "Kemco" },
    .{ "29", "SETA Corporation" },
    .{ "30", "Viacom" },
    .{ "31", "Nintendo" },
    .{ "32", "Bandai" },
    .{ "33", "Ocean Software/Acclaim Entertainment" },
    .{ "34", "Konami" },
    .{ "35", "HectorSoft" },
    .{ "37", "Taito" },
    .{ "38", "Hudson Soft" },
    .{ "39", "Banpresto" },
    .{ "41", "Ubi Soft" },
    .{ "42", "Atlus" },
    .{ "44", "Malibu Interactive" },
    .{ "46", "Angel" },
    .{ "47", "Bullet-Proof Software" },
    .{ "49", "Irem" },
    .{ "50", "Absolute" },
    .{ "51", "Acclaim Entertainment" },
    .{ "52", "Activision" },
    .{ "53", "Sammy USA Corporation" },
    .{ "54", "Konami" },
    .{ "55", "Hi Tech Expressions" },
    .{ "56", "LJN" },
    .{ "57", "Matchbox" },
    .{ "58", "Mattel" },
    .{ "59", "Milton Bradley Company" },
    .{ "60", "Titus Interactive" },
    .{ "61", "Virgin Games Ltd." },
    .{ "64", "Lucasfilm Games" },
    .{ "67", "Ocean Software" },
    .{ "69", "EA (Electronic Arts)" },
    .{ "70", "Infogrames" },
    .{ "71", "Interplay Entertainment" },
    .{ "72", "Broderbund" },
    .{ "73", "Sculptured Software" },
    .{ "75", "The Sales Curve Limited" },
    .{ "78", "THQ" },
    .{ "79", "Accolade" },
    .{ "80", "Misawa Entertainment" },
    .{ "83", "LOZC G." },
    .{ "86", "Tokuma Shoten" },
    .{ "87", "Tsukuda Original" },
    .{ "91", "Chunsoft Co." },
    .{ "92", "Video System" },
    .{ "93", "Ocean Software/Acclaim Entertainment" },
    .{ "95", "Varie" },
    .{ "96", "Yonezawa/S'Pal" },
    .{ "97", "Kaneko" },
    .{ "99", "Pack-In-Video" },
    .{ "9H", "Bottom Up" },
    .{ "A4", "Konami (Yu-Gi-Oh!)" },
    .{ "BL", "MTO" },
    .{ "DK", "Kodansha" },
});

/// From before the SGB, 0x33 isn't one, it says the new code's in use
/// https://gbdev.io/pandocs/The_Cartridge_Header.html#014b--old-licensee-code
const old_codes: [256]?[]const u8 = blk: {
    var codes: [256]?[]const u8 = @splat(null);
    codes[0x00] = "None";
    codes[0x01] = "Nintendo";
    codes[0x08] = "Capcom";
    codes[0x09] = "HOT-B";
    codes[0x0A] = "Jaleco";
    codes[0x0B] = "Coconuts Japan";
    codes[0x0C] = "Elite Systems";
    codes[0x13] = "EA (Electronic Arts)";
    codes[0x18] = "Hudson Soft";
    codes[0x19] = "ITC Entertainment";
    codes[0x1A] = "Yanoman";
    codes[0x1D] = "Japan Clary";
    codes[0x1F] = "Virgin Games Ltd.";
    codes[0x24] = "PCM Complete";
    codes[0x25] = "San-X";
    codes[0x28] = "Kemco";
    codes[0x29] = "SETA Corporation";
    codes[0x30] = "Infogrames";
    codes[0x31] = "Nintendo";
    codes[0x32] = "Bandai";
    codes[0x34] = "Konami";
    codes[0x35] = "HectorSoft";
    codes[0x38] = "Capcom";
    codes[0x39] = "Banpresto";
    codes[0x3C] = "Entertainment Interactive";
    codes[0x3E] = "Gremlin";
    codes[0x41] = "Ubi Soft";
    codes[0x42] = "Atlus";
    codes[0x44] = "Malibu Interactive";
    codes[0x46] = "Angel";
    codes[0x47] = "Spectrum HoloByte";
    codes[0x49] = "Irem";
    codes[0x4A] = "Virgin Games Ltd.";
    codes[0x4D] = "Malibu Interactive";
    codes[0x4F] = "U.S. Gold";
    codes[0x50] = "Absolute";
    codes[0x51] = "Acclaim Entertainment";
    codes[0x52] = "Activision";
    codes[0x53] = "Sammy USA Corporation";
    codes[0x54] = "GameTek";
    codes[0x55] = "Park Place";
    codes[0x56] = "LJN";
    codes[0x57] = "Matchbox";
    codes[0x59] = "Milton Bradley Company";
    codes[0x5A] = "Mindscape";
    codes[0x5B] = "Romstar";
    codes[0x5C] = "Naxat Soft";
    codes[0x5D] = "Tradewest";
    codes[0x60] = "Titus Interactive";
    codes[0x61] = "Virgin Games Ltd.";
    codes[0x67] = "Ocean Software";
    codes[0x69] = "EA (Electronic Arts)";
    codes[0x6E] = "Elite Systems";
    codes[0x6F] = "Electro Brain";
    codes[0x70] = "Infogrames";
    codes[0x71] = "Interplay Entertainment";
    codes[0x72] = "Broderbund";
    codes[0x73] = "Sculptured Software";
    codes[0x75] = "The Sales Curve Limited";
    codes[0x78] = "THQ";
    codes[0x79] = "Accolade";
    codes[0x7A] = "Triffix Entertainment";
    codes[0x7C] = "MicroProse";
    codes[0x7F] = "Kemco";
    codes[0x80] = "Misawa Entertainment";
    codes[0x83] = "LOZC G.";
    codes[0x86] = "Tokuma Shoten";
    codes[0x8B] = "Bullet-Proof Software";
    codes[0x8C] = "Vic Tokai Corp.";
    codes[0x8E] = "Ape Inc.";
    codes[0x8F] = "I'Max";
    codes[0x91] = "Chunsoft Co.";
    codes[0x92] = "Video System";
    codes[0x93] = "Tsubaraya Productions";
    codes[0x95] = "Varie";
    codes[0x96] = "Yonezawa/S'Pal";
    codes[0x97] = "Kemco";
    codes[0x99] = "Arc";
    codes[0x9A] = "Nihon Bussan";
    codes[0x9B] = "Tecmo";
    codes[0x9C] = "Imagineer";
    codes[0x9D] = "Banpresto";
    codes[0x9F] = "Nova";
    codes[0xA1] = "Hori Electric";
    codes[0xA2] = "Bandai";
    codes[0xA4] = "Konami";
    codes[0xA6] = "Kawada";
    codes[0xA7] = "Takara";
    codes[0xA9] = "Technos Japan";
    codes[0xAA] = "Broderbund";
    codes[0xAC] = "Toei Animation";
    codes[0xAD] = "Toho";
    codes[0xAF] = "Namco";
    codes[0xB0] = "Acclaim Entertainment";
    codes[0xB1] = "ASCII Corporation or Nexsoft";
    codes[0xB2] = "Bandai";
    codes[0xB4] = "Square Enix";
    codes[0xB6] = "HAL Laboratory";
    codes[0xB7] = "SNK";
    codes[0xB9] = "Pony Canyon";
    codes[0xBA] = "Culture Brain";
    codes[0xBB] = "Sunsoft";
    codes[0xBD] = "Sony Imagesoft";
    codes[0xBF] = "Sammy Corporation";
    codes[0xC0] = "Taito";
    codes[0xC2] = "Kemco";
    codes[0xC3] = "Square";
    codes[0xC4] = "Tokuma Shoten";
    codes[0xC5] = "Data East";
    codes[0xC6] = "Tonkin House";
    codes[0xC8] = "Koei";
    codes[0xC9] = "UFL";
    codes[0xCA] = "Ultra Games";
    codes[0xCB] = "VAP, Inc.";
    codes[0xCC] = "Use Corporation";
    codes[0xCD] = "Meldac";
    codes[0xCE] = "Pony Canyon";
    codes[0xCF] = "Angel";
    codes[0xD0] = "Taito";
    codes[0xD1] = "SOFEL (Software Engineering Lab)";
    codes[0xD2] = "Quest";
    codes[0xD3] = "Sigma Enterprises";
    codes[0xD4] = "ASK Kodansha Co.";
    codes[0xD6] = "Naxat Soft";
    codes[0xD7] = "Copya System";
    codes[0xD9] = "Banpresto";
    codes[0xDA] = "Tomy";
    codes[0xDB] = "LJN";
    codes[0xDD] = "Nippon Computer Systems";
    codes[0xDE] = "Human Ent.";
    codes[0xDF] = "Altron";
    codes[0xE0] = "Jaleco";
    codes[0xE1] = "Towa Chiki";
    codes[0xE2] = "Yutaka";
    codes[0xE3] = "Varie";
    codes[0xE5] = "Epoch";
    codes[0xE7] = "Athena";
    codes[0xE8] = "Asmik Ace Entertainment";
    codes[0xE9] = "Natsume";
    codes[0xEA] = "King Records";
    codes[0xEB] = "Atlus";
    codes[0xEC] = "Epic/Sony Records";
    codes[0xEE] = "IGS";
    codes[0xF0] = "A Wave";
    codes[0xF3] = "Extreme Entertainment";
    codes[0xFF] = "LJN";
    break :blk codes;
};

test "a publisher's name from either code" {
    try std.testing.expectEqualStrings("Nintendo Research & Development 1", name(.{ .new = "01" }).?);
    try std.testing.expectEqualStrings("Konami (Yu-Gi-Oh!)", name(.{ .new = "A4" }).?);
    try std.testing.expectEqualStrings("Nintendo", name(.{ .old = 0x01 }).?);
    try std.testing.expectEqualStrings("Bullet-Proof Software", name(.{ .old = 0x8B }).?);
    try std.testing.expectEqual(null, name(.{ .new = "ZZ" }));
    try std.testing.expectEqual(null, name(.{ .old = 0x33 }));
}
