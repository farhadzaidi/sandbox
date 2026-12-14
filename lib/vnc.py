"""A small VNC client: types keys into a VM's screen and saves screenshots, for the few steps no
command can reach, such as macOS Recovery. Standard library only.

    python3 -I lib/vnc.py vnc://:password@127.0.0.1:5900 STEP...

Steps run in order:
    wait:<seconds>          sleep
    text:<characters>       type the characters
    key:<name>              press and release a key: Return, Tab, Escape, Right, Left, Up, Down,
                            Space, or a single character
    click:<x>,<y>           click the left button there, in the screen's own pixels
    combo:<a>+<b>[+<c>]     hold the keys in order, then release them: Super (Command), Alt
                            (Option), Shift, Control, and any key name above
    shot:<file.png>         save the screen
"""

import os
import socket
import struct
import sys
import time
import urllib.parse
import zlib

KEYSYMS = {
    "Return": 0xFF0D,
    "Tab": 0xFF09,
    "Escape": 0xFF1B,
    "BackSpace": 0xFF08,
    "Left": 0xFF51,
    "Up": 0xFF52,
    "Right": 0xFF53,
    "Down": 0xFF54,
    "Space": 0x20,
    "Shift": 0xFFE1,
    "Control": 0xFFE3,
    "Alt": 0xFFE9,
    "Meta": 0xFFE7,
    "Super": 0xFFEB,
}

# Characters typed with Shift held on a US keyboard.
SHIFTED = set('~!@#$%^&*()_+{}|:"<>?') | set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

# --- DES, for the VNC password challenge (FIPS 46-3) -------------------------------------------

IP = [58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4, 62, 54, 46, 38, 30, 22, 14, 6,
      64, 56, 48, 40, 32, 24, 16, 8, 57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
      61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7]
FP = [40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31, 38, 6, 46, 14, 54, 22, 62, 30,
      37, 5, 45, 13, 53, 21, 61, 29, 36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
      34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25]
E = [32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, 8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
     16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25, 24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1]
P = [16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
     2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25]
PC1 = [57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35, 27, 19, 11, 3,
       60, 52, 44, 36, 63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37,
       29, 21, 13, 5, 28, 20, 12, 4]
PC2 = [14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10, 23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
       41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48, 44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32]
SHIFTS = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1]
SBOX = [
    [14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, 0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
     4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0, 15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13],
    [15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, 3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
     0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15, 13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9],
    [10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, 13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
     13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7, 1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12],
    [7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, 13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
     10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4, 3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14],
    [2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, 14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
     4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14, 11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3],
    [12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, 10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
     9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6, 4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13],
    [4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, 13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
     1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2, 6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12],
    [13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, 1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
     7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8, 2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11],
]


def permute(value, table, width):
    out = 0
    for position in table:
        out = (out << 1) | ((value >> (width - position)) & 1)
    return out


def des_encrypt_block(key, block):
    key_bits = permute(int.from_bytes(key, "big"), PC1, 64)
    left_key, right_key = key_bits >> 28, key_bits & 0xFFFFFFF
    subkeys = []
    for shift in SHIFTS:
        left_key = ((left_key << shift) | (left_key >> (28 - shift))) & 0xFFFFFFF
        right_key = ((right_key << shift) | (right_key >> (28 - shift))) & 0xFFFFFFF
        subkeys.append(permute((left_key << 28) | right_key, PC2, 56))
    bits = permute(int.from_bytes(block, "big"), IP, 64)
    left, right = bits >> 32, bits & 0xFFFFFFFF
    for subkey in subkeys:
        mixed = permute(right, E, 32) ^ subkey
        substituted = 0
        for box in range(8):
            chunk = (mixed >> (42 - 6 * box)) & 0x3F
            row = ((chunk & 0x20) >> 4) | (chunk & 1)
            substituted = (substituted << 4) | SBOX[box][row * 16 + ((chunk >> 1) & 0xF)]
        left, right = right, left ^ permute(substituted, P, 32)
    return permute((right << 32) | left, FP, 64).to_bytes(8, "big")


def vnc_response(password, challenge):
    # VNC uses the password, cut or padded to 8 bytes, with each byte's bits reversed, as the key.
    key = bytes(int(f"{byte:08b}"[::-1], 2) for byte in password.encode()[:8].ljust(8, b"\0"))
    return des_encrypt_block(key, challenge[:8]) + des_encrypt_block(key, challenge[8:])


# --- RFB ------------------------------------------------------------------------------------


class Client:
    def __init__(self, url):
        parts = urllib.parse.urlparse(url)
        self.sock = socket.create_connection((parts.hostname or "127.0.0.1", parts.port or 5900), timeout=30)
        self.handshake(urllib.parse.unquote(parts.password or ""))

    def read(self, count):
        data = b""
        while len(data) < count:
            chunk = self.sock.recv(count - len(data))
            if not chunk:
                raise ConnectionError("the VNC server closed the connection")
            data += chunk
        return data

    def handshake(self, password):
        version = self.read(12)
        if not version.startswith(b"RFB "):
            raise ConnectionError(f"not a VNC server: {version!r}")
        self.sock.sendall(b"RFB 003.008\n")
        types = self.read(self.read(1)[0])
        if 2 in types and password:
            self.sock.sendall(bytes([2]))
            self.sock.sendall(vnc_response(password, self.read(16)))
        elif 1 in types:
            self.sock.sendall(bytes([1]))
        else:
            raise ConnectionError(f"no security type this client speaks: {list(types)}")
        (result,) = struct.unpack(">I", self.read(4))
        if result != 0:
            raise ConnectionError("VNC authentication failed")
        self.sock.sendall(bytes([1]))  # share the screen
        self.width, self.height = struct.unpack(">HH", self.read(4))
        self.read(16)
        self.read(struct.unpack(">I", self.read(4))[0])
        # 32-bit true color, little-endian: blue, green, red, unused.
        self.sock.sendall(struct.pack(">BxxxBBBBHHHBBBxxx", 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0))
        # Raw, plus the pseudo-encodings for a screen that changes size, which Apple's VNC server
        # (Virtualization framework) expects and otherwise drops the connection over.
        encodings = (0, -223, -308)
        self.sock.sendall(struct.pack(">BxH", 2, len(encodings)) + struct.pack(f">{len(encodings)}i", *encodings))

    def click(self, x, y):
        # Move there, press the left button, release it.
        for mask in (0, 1, 0):
            self.sock.sendall(struct.pack(">BBHH", 5, mask, x, y))
            time.sleep(0.1)

    def key(self, keysym, down):
        self.sock.sendall(struct.pack(">BBxxI", 4, 1 if down else 0, keysym))

    def tap(self, keysym, shift=False):
        if shift:
            self.key(KEYSYMS["Shift"], True)
        self.key(keysym, True)
        time.sleep(0.03)
        self.key(keysym, False)
        if shift:
            self.key(KEYSYMS["Shift"], False)
        time.sleep(0.05)

    def resize(self, width, height):
        self.width, self.height = width, height

    def screenshot(self, path):
        # An update can carry only a size change; ask again until one carries the pixels.
        for _ in range(10):
            pixels = self.update()
            if pixels is not None:
                write_png(path, self.width, self.height, pixels)
                return
        raise ConnectionError("the VNC server sent no picture")

    # Asks for the whole screen and returns its pixels, or None when the update held none.
    def update(self):
        self.sock.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, self.width, self.height))
        pixels = bytearray(self.width * self.height * 4)
        painted = False
        while True:
            kind = self.read(1)[0]
            if kind == 0:
                break
            if kind == 1:  # colour map entries
                _, _, count = struct.unpack(">xHH", self.read(5))
                self.read(count * 6)
            elif kind == 2:  # bell
                continue
            elif kind == 3:  # cut text
                self.read(3)
                self.read(struct.unpack(">I", self.read(4))[0])
            else:
                raise ConnectionError(f"unexpected server message {kind}")
        (count,) = struct.unpack(">xH", self.read(3))
        for _ in range(count):
            x, y, w, h, encoding = struct.unpack(">HHHHi", self.read(12))
            if encoding == -223:  # DesktopSize: the screen is now w x h
                self.resize(w, h)
                pixels = bytearray(self.width * self.height * 4)
                continue
            if encoding == -308:  # ExtendedDesktopSize: also a list of screens
                screens = self.read(4)[0]
                self.read(16 * screens)
                self.resize(w, h)
                pixels = bytearray(self.width * self.height * 4)
                continue
            if encoding != 0:
                raise ConnectionError(f"unexpected encoding {encoding}")
            painted = True
            data = self.read(w * h * 4)
            for row in range(h):
                start = ((y + row) * self.width + x) * 4
                pixels[start:start + w * 4] = data[row * w * 4:(row + 1) * w * 4]
        return pixels if painted else None


def write_png(path, width, height, bgrx):
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        line = bgrx[y * width * 4:(y + 1) * width * 4]
        for x in range(width):
            blue, green, red = line[x * 4], line[x * 4 + 1], line[x * 4 + 2]
            rows += bytes((red, green, blue))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n")
        file.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)))
        file.write(chunk(b"IDAT", zlib.compress(bytes(rows), 6)))
        file.write(chunk(b"IEND", b""))


def keysym_of(name):
    if name in KEYSYMS:
        return KEYSYMS[name]
    if len(name) == 1:
        return ord(name)
    raise SystemExit(f"unknown key: {name}")


def run(client, step):
    kind, _, value = step.partition(":")
    if kind == "wait":
        time.sleep(float(value))
    elif kind == "text":
        for character in value:
            client.tap(keysym_of(character), shift=character in SHIFTED)
    elif kind == "key":
        client.tap(keysym_of(value))
    elif kind == "combo":
        keys = [keysym_of(name) for name in value.split("+")]
        for keysym in keys:
            client.key(keysym, True)
            time.sleep(0.05)
        for keysym in reversed(keys):
            client.key(keysym, False)
        time.sleep(0.1)
    elif kind == "click":
        x, y = (int(n) for n in value.split(","))
        client.click(x, y)
    elif kind == "shot":
        client.screenshot(os.path.abspath(value))
    else:
        raise SystemExit(f"unknown step: {step}")


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    client = Client(sys.argv[1])
    for step in sys.argv[2:]:
        run(client, step)


if __name__ == "__main__":
    main()
