#!/usr/bin/env python3
"""Write the EDID for the virtual display that Moonlight streams: make-edid.py <file>.

The kernel loads it on an empty port, so the driver sees a monitor with these modes.
"""
import sys

NAME = b"NautilusVD"
WIDTH_MM, HEIGHT_MM = 600, 340
MAX_CLOCK_MHZ = 600


def timing(clock_khz, h, hfront, hsync, htotal, v, vfront, vsync, vtotal):
    """An 18-byte detailed timing descriptor."""
    hblank, vblank = htotal - h, vtotal - v
    clock = clock_khz // 10
    return bytes([
        clock & 0xFF, clock >> 8,
        h & 0xFF, hblank & 0xFF, (h >> 8) << 4 | hblank >> 8,
        v & 0xFF, vblank & 0xFF, (v >> 8) << 4 | vblank >> 8,
        hfront & 0xFF, hsync & 0xFF, (vfront & 0xF) << 4 | (vsync & 0xF),
        (hfront >> 8) << 6 | (hsync >> 8) << 4 | (vfront >> 4) << 2 | vsync >> 4,
        WIDTH_MM & 0xFF, HEIGHT_MM & 0xFF, (WIDTH_MM >> 8) << 4 | HEIGHT_MM >> 8,
        0, 0, 0x1E,
    ])


UHD_60 = timing(594000, 3840, 176, 88, 4400, 2160, 8, 10, 2250)
QHD_120 = timing(497750, 2560, 48, 32, 2720, 1440, 3, 5, 1525)
DECK_90 = timing(108220, 1280, 48, 32, 1440, 800, 3, 6, 835)
DECK_60 = timing(71000, 1280, 48, 32, 1440, 800, 3, 6, 823)


def checksummed(block):
    block = block.ljust(127, b"\0")
    assert len(block) == 127, "EDID block is too long"
    return block + bytes([-sum(block) % 256])


def base_block():
    manufacturer = (ord("N") - 64) << 10 | (ord("A") - 64) << 5 | (ord("U") - 64)
    # 24-120 Hz vertical; 30-280 kHz horizontal (byte 4 adds 255 to the maximum).
    limits = bytes([0, 0, 0, 0xFD, 0x08, 24, 120, 30, 280 - 255, 119, 0x00, 0x0A]) + b" " * 6
    name = bytes([0, 0, 0, 0xFC, 0]) + (NAME + b"\n").ljust(13)
    return checksummed(
        b"\x00\xff\xff\xff\xff\xff\xff\x00"
        + manufacturer.to_bytes(2, "big")
        + bytes([1, 0, 0, 0, 0, 0, 1, 36])  # product, serial, week, year 2026
        + bytes([1, 4, 0xB2, WIDTH_MM // 10, HEIGHT_MM // 10, 120, 0x07])  # 10-bit HDMI
        + bytes.fromhex("ee91a3544c99260f5054")  # sRGB primaries
        + bytes(3)
        + b"\x01\x01" * 8
        + UHD_60 + QHD_120 + limits + name
        + bytes([1])  # one extension
    )


def data_block(tag, payload):
    return bytes([tag << 5 | len(payload)]) + payload


def extension_block():
    data = (
        data_block(2, bytes([97, 118, 63, 16, 96, 1]))  # 4K60, 4K120, 1080p120, 1080p60, 4K50, 480p
        + data_block(3, bytes([0x03, 0x0C, 0x00, 0x10, 0x00, 0x78, 340 // 5]))
        + data_block(3, bytes([0xD8, 0x5D, 0xC4, 1, MAX_CLOCK_MHZ // 5, 0x80, 0]))
        + data_block(7, bytes([0, 0x40]))  # selectable RGB range
    )
    return checksummed(bytes([2, 3, 4 + len(data), 0]) + data + DECK_90 + DECK_60)


if __name__ == "__main__":
    with open(sys.argv[1], "wb") as f:
        f.write(base_block() + extension_block())
