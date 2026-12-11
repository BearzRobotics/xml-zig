// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Input encodings besides UTF-8 and UTF-16: what a declared `encoding="..."` means, and the
//! character tables of the WHATWG Encoding Standard (https://encoding.spec.whatwg.org/), which
//! `encoding_data.zig` holds. See docs/decisions/0003-more-input-encodings.md.
//!
//! The byte-by-byte decoding itself is in `reader.zig`, because it takes its bytes from the
//! reader's counted input; this file is pure data and lookups.

const std = @import("std");
const data = @import("encoding_data.zig");

pub const Name = data.Name;

/// What a declared encoding name asks for.
pub const Declared = union(enum) {
    utf8,
    /// `us-ascii`: UTF-8 input in which every byte of 0x80 or more is an error.
    ascii,
    /// ISO-8859-1 proper: every byte is the code point of the same value (not windows-1252).
    latin1,
    /// `utf-16`: either byte order, found from the byte order mark or the first characters.
    utf16,
    utf16le,
    utf16be,
    /// A WHATWG single-byte encoding.
    single_byte: Name,
    shift_jis,
    euc_jp,
};

/// An index entry the standard leaves unmapped (no character has this code unit).
pub const undefined_unit: u16 = 0xFFFF;

/// The labels that XML gives its own meaning, as it always had, where the WHATWG table folds them
/// into windows-1252 (a browser has to read mislabelled HTML; an XML processor is told the
/// truth): the standard's labels of US-ASCII and of ISO-8859-1, plus `latin-1` (not in the standard).
const xml_ascii = [_][]const u8{ "us-ascii", "ascii", "ansi_x3.4-1968" };
const xml_latin1 = [_][]const u8{
    "iso-8859-1",  "iso8859-1", "iso88591", "iso_8859-1", "iso_8859-1:1987", "iso-ir-100",
    "csisolatin1", "l1",        "latin1",   "latin-1",    "cp819",           "ibm819",
};

/// The meaning of a declared encoding name, compared without regard to ASCII case (XML 1.0 4.3.3:
/// encoding names are case-insensitive); null if the library does not read it.
pub fn lookup(name: []const u8) ?Declared {
    const eql = std.ascii.eqlIgnoreCase;
    for (xml_ascii) |l| if (eql(name, l)) return .ascii;
    for (xml_latin1) |l| if (eql(name, l)) return .latin1;
    // `utf-16` is the XML name for "either order"; the standard's label of the same name means
    // little-endian, but only when there is no byte order mark, which XML handles by detection.
    // The other labels of the standard's UTF-16LE are taken the same way: they are accepted for a
    // document detected as UTF-16 in either order, and only `utf-16le` and `utf-16be` are strict.
    if (eql(name, "utf-16le")) return .utf16le;
    if (eql(name, "utf-16be")) return .utf16be;
    for (data.labels) |l| {
        if (!eql(name, l.label)) continue;
        return switch (l.name) {
            .utf_8 => .utf8,
            .utf_16le, .utf_16be => .utf16,
            .shift_jis => .shift_jis,
            .euc_jp => .euc_jp,
            else => .{ .single_byte = l.name },
        };
    }
    return null;
}

/// Bytes 0x80-0xFF of a single-byte encoding as UTF-16 code units (`undefined_unit` for a byte
/// the encoding leaves undefined).
pub fn singleByteTable(name: Name) *const [128]u16 {
    return &data.single_byte[@backingInt(name) - data.single_byte_first];
}

/// The character of `index-jis0208` at a pointer, if any.
pub fn jis0208(pointer: usize) ?u16 {
    if (pointer >= data.jis0208.len) return null;
    const u = data.jis0208[pointer];
    return if (u == undefined_unit) null else u;
}

/// The character of `index-jis0212` at a pointer, if any.
pub fn jis0212(pointer: usize) ?u16 {
    if (pointer >= data.jis0212.len) return null;
    const u = data.jis0212[pointer];
    return if (u == undefined_unit) null else u;
}

/// Shift_JIS, two-byte form: the character for lead byte `lead` (0x81-0x9F, 0xE0-0xFC) and
/// trail byte `trail` (0x40-0x7E, 0x80-0xFC), following the standard's decoder
/// (section 13.3.1): the pointer is into `index-jis0208`, except that the 1880 pointers
/// 8836-10715 are the private use characters U+E000 on.
pub fn shiftJisPair(lead: u8, trail: u8) ?u16 {
    if (!((lead >= 0x81 and lead <= 0x9F) or (lead >= 0xE0 and lead <= 0xFC))) return null;
    if (!((trail >= 0x40 and trail <= 0x7E) or (trail >= 0x80 and trail <= 0xFC))) return null;
    const lead_offset: usize = if (lead < 0xA0) 0x81 else 0xC1;
    const offset: usize = if (trail < 0x7F) 0x40 else 0x41;
    const pointer = (@as(usize, lead) - lead_offset) * 188 + trail - offset;
    if (pointer >= 8836 and pointer <= 10715) return @intCast(0xE000 - 8836 + pointer);
    return jis0208(pointer);
}

/// EUC-JP, two-byte form: lead and trail bytes both 0xA1-0xFE (section 13.1.1); `jis0212` selects
/// the supplementary kanji (after a 0x8F byte).
pub fn eucJpPair(lead: u8, trail: u8, supplementary: bool) ?u16 {
    if (lead < 0xA1 or lead > 0xFE or trail < 0xA1 or trail > 0xFE) return null;
    const pointer = (@as(usize, lead) - 0xA1) * 94 + trail - 0xA1;
    return if (supplementary) jis0212(pointer) else jis0208(pointer);
}

const testing = std.testing;

test "labels: the XML meaning of the ones the standard folds, the standard's for the rest" {
    try testing.expectEqual(Declared.utf8, lookup("UTF8").?);
    try testing.expectEqual(Declared.utf8, lookup("Unicode-1-1-UTF-8").?);
    try testing.expectEqual(Declared.ascii, lookup("US-ASCII").?);
    try testing.expectEqual(Declared.latin1, lookup("ISO-8859-1").?);
    try testing.expectEqual(Declared.latin1, lookup("latin1").?);
    try testing.expectEqual(Name.windows_1252, lookup("cp1252").?.single_byte);
    try testing.expectEqual(Name.windows_1252, lookup("windows-1252").?.single_byte);
    try testing.expectEqual(Name.iso_8859_2, lookup("ISO-8859-2").?.single_byte);
    try testing.expectEqual(Name.windows_1254, lookup("iso-8859-9").?.single_byte);
    try testing.expectEqual(Name.windows_874, lookup("iso-8859-11").?.single_byte);
    try testing.expectEqual(Name.koi8_r, lookup("koi8-r").?.single_byte);
    try testing.expectEqual(Declared.shift_jis, lookup("Shift_JIS").?);
    try testing.expectEqual(Declared.shift_jis, lookup("sjis").?);
    try testing.expectEqual(Declared.euc_jp, lookup("EUC-JP").?);
    try testing.expectEqual(Declared.utf16, lookup("utf-16").?);
    try testing.expectEqual(Declared.utf16le, lookup("UTF-16LE").?);
    // Not read: Chinese and Korean encodings, ISO-2022-JP, the standard's `replacement` labels,
    // x-user-defined, names that are not labels at all, and a label with stray white space.
    for ([_][]const u8{ "gbk", "big5", "euc-kr", "iso-2022-jp", "hz-gb-2312", "x-user-defined", "ebcdic", "utf_8", "", " utf-8" }) |n|
        try testing.expectEqual(@as(?Declared, null), lookup(n));
}

test "every label of the table resolves to its own encoding unless XML overrides it" {
    for (data.labels) |l| {
        const got = lookup(l.label) orelse return error.TestUnexpectedResult;
        switch (got) {
            .ascii, .latin1 => try testing.expectEqual(Name.windows_1252, l.name),
            .utf8 => try testing.expectEqual(Name.utf_8, l.name),
            .utf16, .utf16le, .utf16be => try testing.expect(l.name == .utf_16le or l.name == .utf_16be),
            .single_byte => |n| try testing.expectEqual(l.name, n),
            .shift_jis => try testing.expectEqual(Name.shift_jis, l.name),
            .euc_jp => try testing.expectEqual(Name.euc_jp, l.name),
        }
    }
}

test "windows-1252 has the 0x80-0x9F characters the reader always had" {
    const t = singleByteTable(.windows_1252);
    try testing.expectEqual(@as(u16, 0x20AC), t[0x80 - 0x80]);
    try testing.expectEqual(@as(u16, 0x0081), t[0x81 - 0x80]);
    try testing.expectEqual(@as(u16, 0x0178), t[0x9F - 0x80]);
    try testing.expectEqual(@as(u16, 0x00A0), t[0xA0 - 0x80]);
    try testing.expectEqual(@as(u16, 0x00FF), t[0xFF - 0x80]);
}

test "the Shift_JIS and EUC-JP pairs of well-known characters" {
    // 日 U+65E5 is 0x93FA in Shift_JIS and 0xC6FC in EUC-JP; 亜 U+4E9C is the first kanji.
    try testing.expectEqual(@as(?u16, 0x65E5), shiftJisPair(0x93, 0xFA));
    try testing.expectEqual(@as(?u16, 0x65E5), eucJpPair(0xC6, 0xFC, false));
    try testing.expectEqual(@as(?u16, 0x4E9C), shiftJisPair(0x88, 0x9F));
    // The private use range of Shift_JIS: lead 0xF0 trail 0x40 is pointer 8836.
    try testing.expectEqual(@as(?u16, 0xE000), shiftJisPair(0xF0, 0x40));
    try testing.expectEqual(@as(?u16, null), shiftJisPair(0x81, 0x7F));
    try testing.expectEqual(@as(?u16, null), eucJpPair(0xA1, 0x20, false));
}
