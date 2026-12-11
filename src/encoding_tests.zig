// SPDX-License-Identifier: LGPL-2.1-or-later WITH Simple-Library-Usage-exception
//! Tests of the input encodings of docs/decisions/0003-more-input-encodings.md: labels, every
//! single-byte table, Shift_JIS and EUC-JP, malformed input, limits and positions on the UTF-8
//! form, and identical events however the bytes arrive. The tables themselves are checked
//! against Python's codecs and the WHATWG index files by scripts/compare-codecs.py (not part of
//! `zig build test`, which must not need Python or a download).

const std = @import("std");
const xml = @import("root.zig");
const encodings = @import("encodings.zig");
const data = @import("encoding_data.zig");
const t = @import("tests.zig");
const testing = std.testing;
const Io = std.Io;
const Rand = std.Random;

fn declaration(buf: []u8, label: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "<?xml version='1.0' encoding='{s}'?>", .{label}) catch unreachable;
}

/// The error of reading `src`, with where it was found, or null if it is accepted.
fn failure(src: []const u8, options: xml.Options) !?struct { err: xml.Error, line: u64, column: u64 } {
    var diag: xml.Diagnostic = .{};
    var r: Io.Reader = .fixed(src);
    var rd = xml.Reader.init(testing.allocator, &r, options, &diag);
    defer rd.deinit();
    while (true) {
        const ev = rd.next() catch |e| return .{ .err = e, .line = diag.line, .column = diag.column };
        if (ev == .end_of_document) return null;
    }
}

test "every label of a single-byte encoding decodes all its defined bytes as the table says" {
    var buf: [64]u8 = undefined;
    var doc: std.ArrayList(u8) = .empty;
    defer doc.deinit(testing.allocator);
    var want: std.ArrayList(u8) = .empty;
    defer want.deinit(testing.allocator);
    for (data.labels) |l| {
        const name = switch (encodings.lookup(l.label).?) {
            .single_byte => |n| n,
            else => continue,
        };
        const table = encodings.singleByteTable(name);
        doc.clearRetainingCapacity();
        want.clearRetainingCapacity();
        try doc.appendSlice(testing.allocator, declaration(&buf, l.label));
        try doc.appendSlice(testing.allocator, "<a>");
        for (table, 0..) |unit, i| {
            if (unit == encodings.undefined_unit) continue;
            try doc.append(testing.allocator, @intCast(0x80 + i));
            var u8buf: [4]u8 = undefined;
            const n = try std.unicode.utf8Encode(unit, &u8buf);
            try want.appendSlice(testing.allocator, u8buf[0..n]);
        }
        try doc.appendSlice(testing.allocator, "</a>");
        const got = try t.firstText(doc.items, .{});
        defer testing.allocator.free(got);
        testing.expectEqualStrings(want.items, got) catch |e| {
            std.debug.print("label {s}\n", .{l.label});
            return e;
        };
    }
}

test "single-byte encodings: ASCII below 0x80, and well-known characters above" {
    const cases = [_]struct { label: []const u8, bytes: []const u8, text: []const u8 }{
        .{ .label = "ISO-8859-2", .bytes = "\xB1\xE8\xF8", .text = "\u{105}\u{10d}\u{159}" },
        .{ .label = "iso8859-15", .bytes = "\xA4\xBD", .text = "\u{20ac}\u{153}" },
        .{ .label = "windows-1251", .bytes = "\xCF\xF0\xE8\xE2\xE5\xF2", .text = "\u{41f}\u{440}\u{438}\u{432}\u{435}\u{442}" },
        .{ .label = "koi8-r", .bytes = "\xF0\xD2\xC9\xD7\xC5\xD4", .text = "\u{41f}\u{440}\u{438}\u{432}\u{435}\u{442}" },
        .{ .label = "KOI8-U", .bytes = "\xA4\xA6", .text = "\u{454}\u{456}" },
        .{ .label = "ibm866", .bytes = "\x80\xA0", .text = "\u{410}\u{430}" },
        .{ .label = "macintosh", .bytes = "\x80\x8E", .text = "\u{c4}\u{e9}" },
        .{ .label = "x-mac-cyrillic", .bytes = "\x80\xDF", .text = "\u{410}\u{44f}" },
        .{ .label = "windows-874", .bytes = "\xA1\xE0", .text = "\u{e01}\u{e40}" },
        .{ .label = "windows-1253", .bytes = "\xE1\xE2", .text = "\u{3b1}\u{3b2}" },
        .{ .label = "windows-1254", .bytes = "\xD0\xFD", .text = "\u{11e}\u{131}" },
        .{ .label = "ISO-8859-9", .bytes = "\xD0\xFD", .text = "\u{11e}\u{131}" }, // folded into windows-1254, as the standard says
        .{ .label = "windows-1255", .bytes = "\xE0", .text = "\u{5d0}" },
        .{ .label = "windows-1256", .bytes = "\xC7", .text = "\u{627}" },
        .{ .label = "windows-1257", .bytes = "\xE0", .text = "\u{105}" },
        .{ .label = "windows-1258", .bytes = "\xD0", .text = "\u{110}" },
        .{ .label = "windows-1250", .bytes = "\x8A", .text = "\u{160}" },
        .{ .label = "iso-8859-7", .bytes = "\xE1", .text = "\u{3b1}" },
        .{ .label = "iso-8859-16", .bytes = "\xA4", .text = "\u{20ac}" },
        .{ .label = "UTF8", .bytes = "\xC3\xA9", .text = "\u{e9}" },
    };
    for (cases) |c| {
        var buf: [64]u8 = undefined;
        var doc: [128]u8 = undefined;
        const src = try std.fmt.bufPrint(&doc, "{s}<a>x{s}y</a>", .{ declaration(&buf, c.label), c.bytes });
        const got = try t.firstText(src, .{});
        defer testing.allocator.free(got);
        var want: [32]u8 = undefined;
        const w = try std.fmt.bufPrint(&want, "x{s}y", .{c.text});
        testing.expectEqualStrings(w, got) catch |e| {
            std.debug.print("label {s}\n", .{c.label});
            return e;
        };
    }
}

test "a byte a single-byte encoding leaves undefined is an error at its position" {
    var undefined_bytes: usize = 0;
    var buf: [64]u8 = undefined;
    var doc: [128]u8 = undefined;
    for (std.enums.values(encodings.Name)[data.single_byte_first..]) |name| {
        const table = encodings.singleByteTable(name);
        for (table, 0..) |unit, i| {
            if (unit != encodings.undefined_unit) continue;
            undefined_bytes += 1;
            var label_buf: [32]u8 = undefined;
            const label = std.ascii.upperString(&label_buf, @tagName(name));
            // `iso_8859_2` is the Zig name; the label has hyphens.
            for (label) |*c| if (c.* == '_') {
                c.* = '-';
            };
            const decl = declaration(&buf, label);
            const src2 = try std.fmt.bufPrint(&doc, "{s}<a>{c}</a>", .{ decl, @as(u8, @intCast(0x80 + i)) });
            // The first byte of the text is the undefined one, at column decl.len + 4.
            const got = (try failure(src2, .{})) orelse return error.TestExpectedError;
            testing.expectEqual(error.InvalidCharacter, got.err) catch |e| {
                std.debug.print("{s} byte {x}\n", .{ label, 0x80 + i });
                return e;
            };
            try testing.expectEqual(@as(u64, decl.len + 4), got.column);
        }
    }
    // ISO-8859-3 alone leaves seven bytes undefined; the count is the standard's.
    try testing.expect(undefined_bytes > 20);
}

test "the same document in every single-byte encoding gives the same events however it is read" {
    var buf: [64]u8 = undefined;
    for (data.labels) |l| {
        switch (encodings.lookup(l.label).?) {
            .single_byte => {},
            else => continue,
        }
        // One label per encoding is enough: the first of each name.
        const first = for (data.labels) |m| {
            if (m.name == l.name) break m.label;
        } else unreachable;
        if (!std.mem.eql(u8, first, l.label)) continue;
        var doc: [256]u8 = undefined;
        const src = try std.fmt.bufPrint(&doc, "{s}<r a='x\r\n\x80\xA0'>\r\n\xA1 \xFE<!--\xC0\xC1--><?p \xE0?><![CDATA[\xD0\r]]>&amp;</r>", .{declaration(&buf, l.label)});
        // Replace what the encoding leaves undefined, so that the document is valid in each.
        var fixed: [256]u8 = undefined;
        @memcpy(fixed[0..src.len], src);
        const table = encodings.singleByteTable(l.name);
        const decl_len = declaration(&buf, l.label).len;
        for (fixed[decl_len..src.len]) |*b| {
            if (b.* >= 0x80 and table[b.* - 0x80] == encodings.undefined_unit) b.* = 0xA0;
        }
        const want = try t.transcriptOf(fixed[0..src.len]);
        defer testing.allocator.free(want);
        t.expectSameHoweverRead(fixed[0..src.len], want) catch |e| {
            std.debug.print("encoding {s}\n", .{l.label});
            return e;
        };
    }
}

// Generated with Python's shift_jis / euc_jp from the same text: names, attribute values, text,
// comments, CDATA, a processing instruction and an empty element, all in Japanese, with CR LF and
// a lone CR. The Shift_JIS one has trail bytes that are ASCII characters ('{', 'l', '\\', 'w', 'e').
const sjis_doc = "<?xml version='1.0' encoding='Shift_JIS'?><\x93\xFA\x96{ \x91\xAE='\x92l\xB1&amp;\x95\\'>\x95\xB6\x8E\x9A\r\n\x95\\<!--\x92\x8D\x8E\xDF-->\x83e\x83X\x83g<![CDATA[\x82\xA0<]]><?\x8Ew\x8E\xA6 \x8C\xEA?><\x8B\xF3/>\r</\x93\xFA\x96{>";
const eucjp_doc = "<?xml version='1.0' encoding='EUC-JP'?><\xC6\xFC\xCB\xDC \xC2\xB0='\xC3\xCD\x8E\xB1&amp;\xC9\xBD'>\xCA\xB8\xBB\xFA\r\n\xC9\xBD<!--\xC3\xED\xBC\xE1-->\xA5\xC6\xA5\xB9\xA5\xC8<![CDATA[\xA4\xA2<]]><?\xBB\xD8\xBC\xA8 \xB8\xEC?><\xB6\xF5/>\r</\xC6\xFC\xCB\xDC>";
const japanese_utf8 = "<?xml version='1.0' encoding='UTF-8'?><日本 属='値ｱ&amp;表'>文字\r\n表<!--注釈-->テスト<![CDATA[あ<]]><?指示 語?><空/>\r</日本>";

fn expectJapanese(src: []const u8, label: []const u8) !void {
    const in_utf8 = try t.transcriptOf(japanese_utf8);
    defer testing.allocator.free(in_utf8);
    // Only the declaration's own text differs between the two.
    const bracketed = try std.fmt.allocPrint(testing.allocator, "[{s}]", .{label});
    defer testing.allocator.free(bracketed);
    const want = try std.mem.replaceOwned(u8, testing.allocator, in_utf8, "[UTF-8]", bracketed);
    defer testing.allocator.free(want);
    try testing.expect(std.mem.indexOf(u8, want, "[日本|") != null);
    // The whole document, in memory and through every buffer and chunk size.
    const got = try t.transcriptOf(src);
    defer testing.allocator.free(got);
    // The declaration is read as UTF-8 either way; its text is the same.
    try testing.expectEqualStrings(want, got);
    try t.expectSameHoweverRead(src, want);
}

test "Shift_JIS documents are read, with names, text and ASCII-valued trail bytes" {
    try expectJapanese(sjis_doc, "Shift_JIS");
}

test "EUC-JP documents are read" {
    try expectJapanese(eucjp_doc, "EUC-JP");
}

test "Shift_JIS and EUC-JP: katakana, JIS X 0212, 0x80, and bytes the standard maps specially" {
    const sj = try t.firstText("<?xml version='1.0' encoding='sjis'?><a>\xB1\xDF\x80\x81@\xF0\x40</a>", .{});
    defer testing.allocator.free(sj);
    // 0xB1 0xDF: half-width katakana; 0x80: U+0080; 0x81 0x40: ideographic space; 0xF0 0x40: private use U+E000.
    try testing.expectEqualStrings("\u{ff71}\u{ff9f}\u{80}\u{3000}\u{e000}", sj);
}

test "EUC-JP: JIS X 0212 after 0x8F, and half-width katakana after 0x8E" {
    const got = try t.firstText("<?xml version='1.0' encoding='euc-jp'?><a>\x8F\xB0\xA1\x8E\xB1\xA4\xA2</a>", .{});
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("\u{4e02}\u{ff71}\u{3042}", got);
}

test "malformed Shift_JIS and EUC-JP are errors, never replacement characters" {
    const decl_s = "<?xml version='1.0' encoding='Shift_JIS'?>";
    const decl_e = "<?xml version='1.0' encoding='EUC-JP'?>";
    const Case = struct { src: []const u8, err: xml.Error };
    const cases = [_]Case{
        .{ .src = decl_s ++ "<a>\x81", .err = error.UnexpectedEof }, // lead byte, then the end
        .{ .src = decl_s ++ "<a>\x81</a>", .err = error.InvalidCharacter }, // trail byte out of range
        .{ .src = decl_s ++ "<a>\x81\x7F</a>", .err = error.InvalidCharacter },
        .{ .src = decl_s ++ "<a>\xFD</a>", .err = error.InvalidCharacter },
        .{ .src = decl_s ++ "<a>\xFF</a>", .err = error.InvalidCharacter },
        .{ .src = decl_s ++ "<a>\xEF\xFC</a>", .err = error.InvalidCharacter }, // pointer with no character
        .{ .src = decl_s ++ "<a>\x81\x01</a>", .err = error.InvalidCharacter },
        .{ .src = decl_e ++ "<a>\xA4</a>", .err = error.InvalidCharacter }, // trail is ASCII
        .{ .src = decl_e ++ "<a>\xA4", .err = error.UnexpectedEof },
        .{ .src = decl_e ++ "<a>\x8E", .err = error.UnexpectedEof },
        .{ .src = decl_e ++ "<a>\x8F\xB0", .err = error.UnexpectedEof },
        .{ .src = decl_e ++ "<a>\x8E\xE0</a>", .err = error.InvalidCharacter },
        .{ .src = decl_e ++ "<a>\x80</a>", .err = error.InvalidCharacter },
        .{ .src = decl_e ++ "<a>\xFF\xA1</a>", .err = error.InvalidCharacter },
        .{ .src = decl_e ++ "<a>\x8F\x41\xA1</a>", .err = error.InvalidCharacter },
        .{ .src = decl_e ++ "<a>\xA1\xFF</a>", .err = error.InvalidCharacter },
        // A decoded character must still be an XML Char: U+0000 cannot be, nor can a control.
        .{ .src = decl_s ++ "<a>\x01</a>", .err = error.InvalidCharacter },
        .{ .src = decl_e ++ "<a>\x00</a>", .err = error.InvalidCharacter },
    };
    for (cases) |c| {
        const got = try failure(c.src, .{});
        const got_err: ?xml.Error = if (got) |g| g.err else null;
        testing.expectEqual(@as(?xml.Error, c.err), got_err) catch |e| {
            std.debug.print("case {any}\n", .{c.src});
            return e;
        };
    }
}

test "every two-byte sequence of Shift_JIS and EUC-JP is decoded or refused as the tables say" {
    var doc: [64]u8 = undefined;
    for ([_][]const u8{ "Shift_JIS", "EUC-JP" }) |label| {
        const sjis = label[0] == 'S';
        var decl_buf: [64]u8 = undefined;
        const decl = declaration(&decl_buf, label);
        @memcpy(doc[0..decl.len], decl);
        @memcpy(doc[decl.len..][0..3], "<a>");
        const at = decl.len + 3;
        @memcpy(doc[at + 2 ..][0..4], "</a>");
        var decoded: usize = 0;
        for (0..256) |lead| for (0..256) |trail| {
            doc[at] = @intCast(lead);
            doc[at + 1] = @intCast(trail);
            const src = doc[0 .. at + 6];
            const expected: ?u16 = if (sjis) blk: {
                // Two bytes may also be two characters: ASCII, 0x80 or katakana, then the next byte.
                break :blk encodings.shiftJisPair(@intCast(lead), @intCast(trail));
            } else encodings.eucJpPair(@intCast(lead), @intCast(trail), false);
            const single = if (sjis)
                (lead <= 0x80 or (lead >= 0xA1 and lead <= 0xDF))
            else
                lead < 0x80;
            if (single) continue; // covered by the single-byte checks; the second byte is a new character
            if (!sjis and lead == 0x8E) continue; // katakana pairs, below
            if (!sjis and lead == 0x8F) continue; // three bytes
            const result = try failure(src, .{});
            if (expected != null) {
                decoded += 1;
                try testing.expect(result == null);
                const text = try t.firstText(src, .{});
                defer testing.allocator.free(text);
                var want: [4]u8 = undefined;
                const n = try std.unicode.utf8Encode(expected.?, &want);
                // U+E000... and the rest are all valid XML Chars; so is every mapped character.
                try testing.expectEqualStrings(want[0..n], text);
            } else {
                try testing.expect(result != null);
                try testing.expectEqual(error.InvalidCharacter, result.?.err);
            }
        };
        // 7000 or so characters in each; a table that lost its content would show here.
        try testing.expect(decoded > 6000);
    }
}

test "positions and limits count the UTF-8 form, however the document is encoded" {
    // The declaration is 42 bytes; <a> three more; each kanji below is 3 bytes in UTF-8 and 2 in Shift_JIS.
    const decl = "<?xml version='1.0' encoding='Shift_JIS'?>";
    const src = decl ++ "<a>\x93\xFA\x96{\xFF</a>";
    const got = (try failure(src, .{})).?;
    try testing.expectEqual(error.InvalidCharacter, got.err);
    try testing.expectEqual(@as(u64, 1), got.line);
    try testing.expectEqual(@as(u64, decl.len + 3 + 6 + 1), got.column); // after two kanji of three bytes each
    // The name limit (here on a name of two kanji) counts UTF-8 bytes: the same limits give the same results as for the UTF-8 form.
    const ok = decl ++ "<\x93\xFA\x96{/>";
    const ok_utf8 = "<?xml version='1.0' encoding='UTF-8'?><\u{65e5}\u{672c}/>";
    var refused: usize = 0;
    for (1..13) |limit| {
        const a = try failure(ok, .{ .max_name_bytes = @intCast(limit) });
        const b = try failure(ok_utf8, .{ .max_name_bytes = @intCast(limit) });
        try testing.expectEqual(b == null, a == null);
        if (a != null) refused += 1;
    }
    try testing.expect(refused > 0 and refused < 12); // the limit mattered, and was not always exceeded
    // The input limit counts the bytes of the file (4 for the two kanji), not of the UTF-8 form.
    try testing.expect((try failure(ok, .{ .max_input_bytes = ok.len })) == null);
    try testing.expectEqual(error.LimitExceeded, (try failure(ok, .{ .max_input_bytes = ok.len - 1 })).?.err);
    // A second line: a column restarts after the line end, and counts UTF-8 bytes too.
    const eucjp = "<?xml version='1.0' encoding='EUC-JP'?><a>\r\n\xC6\xFC<b></a>";
    const second = (try failure(eucjp, .{})).?;
    try testing.expectEqual(error.MismatchedTag, second.err);
    try testing.expectEqual(@as(u64, 2), second.line);
}

test "a declared encoding is applied only by the XML declaration, and not against a mark or UTF-16" {
    // No declaration, no switch: bytes are UTF-8, so 0x93 is invalid.
    try testing.expectError(error.InvalidCharacter, t.drain("<a>\x93\xFA</a>", .{}));
    // A processing instruction that looks like a declaration is not one.
    try testing.expectError(error.InvalidCharacter, t.drain("<a><?pi encoding='Shift_JIS'?>\x93</a>", .{}));
    // A byte order mark of another encoding contradicts the declaration.
    for ([_][]const u8{ "Shift_JIS", "EUC-JP", "koi8-r", "ISO-8859-2" }) |label| {
        var buf: [64]u8 = undefined;
        var doc: [128]u8 = undefined;
        const bom = try std.fmt.bufPrint(&doc, "\xEF\xBB\xBF{s}<a/>", .{declaration(&buf, label)});
        try testing.expectError(error.UnsupportedEncoding, t.drain(bom, .{}));
    }
    // UTF-16 with a single-byte declaration, and UTF-8 declared as UTF-16.
    try testing.expectError(error.UnsupportedEncoding, t.drain("\xFF\xFE<\x00?\x00x\x00m\x00l\x00 \x00v\x00e\x00r\x00s\x00i\x00o\x00n\x00=\x00'\x001\x00.\x000\x00'\x00 \x00e\x00n\x00c\x00o\x00d\x00i\x00n\x00g\x00=\x00'\x00k\x00o\x00i\x008\x00-\x00r\x00'\x00?\x00>\x00<\x00a\x00/\x00>\x00", .{}));
    // Labels that mean something else in XML than in the standard keep the XML meaning.
    try testing.expectError(error.InvalidCharacter, t.drain("<?xml version='1.0' encoding='us-ascii'?><a>\xE9</a>", .{}));
    try testing.expectError(error.InvalidCharacter, t.drain("<?xml version='1.0' encoding='ascii'?><a>\xE9</a>", .{}));
    const latin1 = try t.firstText("<?xml version='1.0' encoding='ISO-8859-1'?><a>\x80\x81\xE9</a>", .{});
    defer testing.allocator.free(latin1);
    try testing.expectEqualStrings("\u{80}\u{81}\u{e9}", latin1); // not windows-1252's euro sign
    // UTF8 in any case, and nothing else is accepted for a name the standard does not list.
    for ([_][]const u8{ "UTF8", "utf8", "Utf-8", "x-unicode20utf8" }) |label| {
        var buf: [64]u8 = undefined;
        var doc: [128]u8 = undefined;
        try t.drain(try std.fmt.bufPrint(&doc, "{s}<a>\u{e9}</a>", .{declaration(&buf, label)}), .{});
    }
    for ([_][]const u8{ "utf_8", "GBK", "Big5", "EUC-KR", "ISO-2022-JP", "x-user-defined", "replacement" }) |label| {
        var buf: [64]u8 = undefined;
        var doc: [128]u8 = undefined;
        try testing.expectError(error.UnsupportedEncoding, t.drain(try std.fmt.bufPrint(&doc, "{s}<a/>", .{declaration(&buf, label)}), .{}));
    }
}

test "the reader survives any failed allocation in the new encodings, without leaking" {
    for ([_][]const u8{ sjis_doc, eucjp_doc, "<?xml version='1.0' encoding='koi8-r'?><a b='\xC1'>\xC2<!--\xC3--></a>" }) |src|
        try testing.checkAllAllocationFailures(testing.allocator, t.drainTwice, .{src});
}

test "random and damaged documents in the new encodings never crash and fail the same way when read in pieces" {
    var prng = Rand.DefaultPrng.init(0x5EED_0003);
    const rand = prng.random();
    const labels = [_][]const u8{ "Shift_JIS", "EUC-JP", "koi8-r", "windows-1253", "ISO-8859-3", "windows-1255", "macintosh" };
    var accepted: usize = 0;
    var refused: usize = 0;
    var doc: [200]u8 = undefined;
    for (0..4000) |i| {
        var buf: [64]u8 = undefined;
        const decl = declaration(&buf, labels[i % labels.len]);
        @memcpy(doc[0..decl.len], decl);
        var n = decl.len;
        @memcpy(doc[n..][0..3], "<a>");
        n += 3;
        // Mostly high bytes, so lead and trail bytes meet; a few ASCII ones, tag characters among them.
        const len = rand.uintLessThan(usize, 40);
        for (0..len) |_| {
            doc[n] = if (rand.uintLessThan(u8, 8) == 0) "<>&\r\n a"[rand.uintLessThan(usize, 7)] else rand.int(u8) | 0x80;
            n += 1;
        }
        @memcpy(doc[n..][0..4], "</a>");
        n += 4;
        const src = doc[0..n];
        const whole = try failure(src, .{});
        if (whole == null) accepted += 1 else refused += 1;
        // The same bytes through a source that hands out one or three at a time, with and without a buffer.
        for ([_]usize{ 1, 3 }) |chunk| {
            var small: [4]u8 = undefined;
            var tr = t.Trickle.init(if (chunk == 1) &.{} else &small, src, chunk, null);
            var diag: xml.Diagnostic = .{};
            var rd = xml.Reader.init(testing.allocator, &tr.interface, .{}, &diag);
            defer rd.deinit();
            const err: ?xml.Error = while (true) {
                const ev = rd.next() catch |e| break e;
                if (ev == .end_of_document) break null;
            };
            const whole_err: ?xml.Error = if (whole) |w| w.err else null;
            try testing.expectEqual(whole_err, err);
            if (whole) |w| {
                try testing.expectEqual(w.line, diag.line);
                try testing.expectEqual(w.column, diag.column);
            }
        }
    }
    // Neither all refused nor all accepted: the inputs reach both outcomes.
    try testing.expect(accepted > 200);
    try testing.expect(refused > 200);
}

test "a fault right after a line end is reported on the next line" {
    // The undefined byte is found while the reader looks ahead past the CR.
    const got = (try failure("<?xml version='1.0' encoding='ISO-8859-3'?><a>\r\xA5</a>", .{})).?;
    try testing.expectEqual(error.InvalidCharacter, got.err);
    try testing.expectEqual(@as(u64, 2), got.line);
    try testing.expectEqual(@as(u64, 1), got.column);
    const euc = (try failure("<?xml version='1.0' encoding='EUC-JP'?><a>\r\n\xA4\x41</a>", .{})).?;
    try testing.expectEqual(@as(u64, 2), euc.line);
    try testing.expectEqual(@as(u64, 1), euc.column);
}
