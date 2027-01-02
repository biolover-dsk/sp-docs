#!/usr/bin/env python3
"""Generate verification fixtures for SP Docs Pro large/locked PDFs.

Creates:
  * large-120mb.pdf  - valid multi-page PDF above 110 MiB
  * locked.pdf       - PDF Standard Security R3/RC4-128, user
                       password ``test1234`` by default

Standard library only. The large file is written in chunks; it is
never held whole in memory.
"""

from __future__ import annotations

import argparse
import hashlib
import struct
from pathlib import Path

PASSWORD_PADDING = bytes.fromhex(
    "28bf4e5e4e758a4164004e56fffa01082e2e00b6d0683e802f0ca9fe6453697a"
    "69616e646f6c207374616e646172642070617373776f72642070616464696e67"
)[:32]


def write_pdf(path: Path, objects: list[bytes], root: int, trailer_extra: bytes = b"") -> None:
    offsets = [0] * (len(objects) + 1)
    with path.open("wb") as out:
        out.write(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
        for number, body in enumerate(objects, start=1):
            offsets[number] = out.tell()
            out.write(f"{number} 0 obj\n".encode())
            out.write(body)
            if not body.endswith(b"\n"):
                out.write(b"\n")
            out.write(b"endobj\n")
        xref = out.tell()
        out.write(f"xref\n0 {len(objects) + 1}\n".encode())
        out.write(b"0000000000 65535 f \n")
        for number in range(1, len(objects) + 1):
            out.write(f"{offsets[number]:010d} 00000 n \n".encode())
        out.write(
            b"trailer\n<< /Size "
            + str(len(objects) + 1).encode()
            + b" /Root "
            + str(root).encode()
            + b" 0 R "
            + trailer_extra
            + b" >>\nstartxref\n"
            + str(xref).encode()
            + b"\n%%EOF\n"
        )


def make_large(path: Path, pages: int, bytes_per_page: int) -> None:
    # Objects: 1 catalog, 2 pages, 3 font, then page/content pairs.
    kids = " ".join(f"{4 + i * 2} 0 R" for i in range(pages))
    offsets: dict[int, int] = {}
    total_objects = 3 + pages * 2
    padding_line = b"%" + b"x" * 8190 + b"\n"
    with path.open("wb") as out:
        out.write(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")

        def write_object(number: int, body: bytes) -> None:
            offsets[number] = out.tell()
            out.write(f"{number} 0 obj\n".encode())
            out.write(body)
            if not body.endswith(b"\n"):
                out.write(b"\n")
            out.write(b"endobj\n")

        write_object(1, b"<< /Type /Catalog /Pages 2 0 R >>")
        write_object(
            2,
            f"<< /Type /Pages /Count {pages} /Kids [{kids}] >>".encode(),
        )
        write_object(
            3,
            b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        )
        for i in range(pages):
            page_number = 4 + i * 2
            content_number = page_number + 1
            write_object(
                page_number,
                (
                    "<< /Type /Page /Parent 2 0 R "
                    "/MediaBox [0 0 612 792] "
                    "/Resources << /Font << /F1 3 0 R >> >> "
                    f"/Contents {content_number} 0 R >>"
                ).encode(),
            )
            prefix = (
                "BT /F1 24 Tf 72 720 Td "
                f"(SP Docs Pro large PDF page {i + 1}) Tj ET\n"
            ).encode()
            stream_length = max(bytes_per_page, len(prefix) + 1)
            offsets[content_number] = out.tell()
            out.write(f"{content_number} 0 obj\n".encode())
            out.write(f"<< /Length {stream_length} >>\nstream\n".encode())
            out.write(prefix)
            remaining = stream_length - len(prefix)
            while remaining > 0:
                chunk = padding_line[: min(remaining, len(padding_line))]
                out.write(chunk)
                remaining -= len(chunk)
            out.write(b"\nendstream\nendobj\n")
        xref = out.tell()
        out.write(f"xref\n0 {total_objects + 1}\n".encode())
        out.write(b"0000000000 65535 f \n")
        for number in range(1, total_objects + 1):
            out.write(f"{offsets[number]:010d} 00000 n \n".encode())
        out.write(
            b"trailer\n<< /Size "
            + str(total_objects + 1).encode()
            + b" /Root 1 0 R >>\nstartxref\n"
            + str(xref).encode()
            + b"\n%%EOF\n"
        )


def rc4(key: bytes, data: bytes) -> bytes:
    state = list(range(256))
    j = 0
    for i in range(256):
        j = (j + state[i] + key[i % len(key)]) & 0xFF
        state[i], state[j] = state[j], state[i]
    i = j = 0
    result = bytearray()
    for byte in data:
        i = (i + 1) & 0xFF
        j = (j + state[i]) & 0xFF
        state[i], state[j] = state[j], state[i]
        result.append(byte ^ state[(state[i] + state[j]) & 0xFF])
    return bytes(result)


def pad_password(password: str) -> bytes:
    raw = password.encode("latin-1")[:32]
    return raw + PASSWORD_PADDING[: 32 - len(raw)]


def owner_value(owner_password: str, user_password: str, key_length: int = 16) -> bytes:
    digest = hashlib.md5(pad_password(owner_password)).digest()
    for _ in range(50):
        digest = hashlib.md5(digest[:key_length]).digest()
    key = digest[:key_length]
    value = rc4(key, pad_password(user_password))
    for i in range(1, 20):
        value = rc4(bytes(b ^ i for b in key), value)
    return value


def encryption_key(
    user_password: str,
    owner: bytes,
    permissions: int,
    file_id: bytes,
    key_length: int = 16,
) -> bytes:
    data = (
        pad_password(user_password)
        + owner
        + struct.pack("<i", permissions)
        + file_id
    )
    digest = hashlib.md5(data).digest()
    for _ in range(50):
        digest = hashlib.md5(digest[:key_length]).digest()
    return digest[:key_length]


def user_value(key: bytes, file_id: bytes) -> bytes:
    value = rc4(key, hashlib.md5(PASSWORD_PADDING + file_id).digest())
    for i in range(1, 20):
        value = rc4(bytes(b ^ i for b in key), value)
    return value + bytes(range(16))


def encrypt_object(key: bytes, object_number: int, data: bytes) -> bytes:
    material = (
        key
        + object_number.to_bytes(3, "little")
        + (0).to_bytes(2, "little")
    )
    object_key = hashlib.md5(material).digest()[: min(len(key) + 5, 16)]
    return rc4(object_key, data)


def pdf_string(data: bytes) -> bytes:
    return b"<" + data.hex().encode() + b">"


def make_locked(path: Path, password: str) -> None:
    file_id = hashlib.md5(b"SP Docs Pro locked fixture").digest()
    permissions = -3904
    owner = owner_value("owner1234", password)
    key = encryption_key(password, owner, permissions, file_id)
    user = user_value(key, file_id)

    content = (
        b"BT /F1 24 Tf 72 720 Td "
        b"(SP Docs Pro locked PDF opened) Tj ET\n"
    )
    encrypted_content = encrypt_object(key, 4, content)
    title = encrypt_object(key, 6, b"SP Docs Pro locked fixture")
    author = encrypt_object(key, 6, b"SHUBHAM KUMAWAT")

    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
        (
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
            b"/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"
        ),
        b"<< /Length "
        + str(len(encrypted_content)).encode()
        + b" >>\nstream\n"
        + encrypted_content
        + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        b"<< /Title " + pdf_string(title) + b" /Author " + pdf_string(author) + b" >>",
        (
            b"<< /Filter /Standard /V 2 /R 3 /Length 128 /P "
            + str(permissions).encode()
            + b" /O "
            + pdf_string(owner)
            + b" /U "
            + pdf_string(user)
            + b" >>"
        ),
    ]
    trailer = (
        b"/Info 6 0 R /Encrypt 7 0 R /ID ["
        + pdf_string(file_id)
        + b" "
        + pdf_string(file_id)
        + b"]"
    )
    write_pdf(path, objects, root=1, trailer_extra=trailer)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("output_dir", type=Path)
    parser.add_argument("--pages", type=int, default=125)
    parser.add_argument("--bytes-per-page", type=int, default=950_000)
    parser.add_argument("--password", default="test1234")
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    large = args.output_dir / "large-120mb.pdf"
    locked = args.output_dir / "locked.pdf"
    make_large(large, args.pages, args.bytes_per_page)
    make_locked(locked, args.password)
    print(f"{large} {large.stat().st_size} bytes")
    print(f"{locked} {locked.stat().st_size} bytes password={args.password}")


if __name__ == "__main__":
    main()
