#!/usr/bin/env python3
"""Convert Android sparse data (.new.dat + .transfer.list) to a raw ext4 image."""

import sys

BLOCK_SIZE = 4096


def parse_range_set(src: str):
    nums = [int(x) for x in src.split(",")]
    if len(nums) != nums[0] + 1:
        raise ValueError(f"Invalid range set: {src}")
    return [(nums[i], nums[i + 1]) for i in range(1, len(nums), 2)]


def main():
    if len(sys.argv) != 4:
        print(f"Usage: {sys.argv[0]} <transfer_list> <new_dat> <output_img>")
        sys.exit(1)

    transfer_list_path, new_dat_path, output_img_path = sys.argv[1:4]
    commands = []
    max_block = 0

    with open(transfer_list_path, "r", encoding="utf-8") as tf:
        version = int(tf.readline().strip())
        _new_blocks = int(tf.readline().strip())
        if version >= 2:
            tf.readline()  # stash entries
            tf.readline()  # stash max blocks
        for line in tf:
            line = line.strip()
            if not line:
                continue
            parts = line.split(" ")
            cmd = parts[0]
            if cmd in ("erase", "new", "zero"):
                ranges = parse_range_set(parts[1])
                for _, end in ranges:
                    max_block = max(max_block, end)
                commands.append((cmd, ranges))

    with open(new_dat_path, "rb") as df, open(output_img_path, "wb") as out:
        out.truncate(max_block * BLOCK_SIZE)
        for cmd, ranges in commands:
            if cmd == "new":
                for begin, end in ranges:
                    count = end - begin
                    out.seek(begin * BLOCK_SIZE)
                    out.write(df.read(count * BLOCK_SIZE))

    print(f"Wrote raw image: {output_img_path} ({max_block * BLOCK_SIZE} bytes)")


if __name__ == "__main__":
    main()
