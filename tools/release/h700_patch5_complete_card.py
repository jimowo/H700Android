"""Compose the tested recovery and TF2 upgrade with factory first-boot userdata."""
import argparse
import gzip
import hashlib
import shutil
import tempfile
import zipfile
from pathlib import Path

from android_sparse_to_raw import convert
from package_h700_magisk31 import BOOT_OFFSET, BOOT_BYTES
from verify_002 import RANGES, RAW_BYTES, constrained, require, sha, stream_ranges, verify_gpt

BASE = "8bfb6812c66e1c214e3fadacac72b8ff89d4f462753b5b0132420631ffd04e44"
BOOT = "22ca4c0b417d15183c9c6d23d4405d58a87b6b9e25bddea6eb6789896c308720"
UPDATE = "4bfaae7be46c6d604849df12e2f5a755c572d93cdcd2cb4da934e741479f0970"
PARTITIONS = {"system":"a5fd9bbe20fd2f873eae78bc1a976213492d782eaf8fbb4294d0833866fd1a0a",
              "vendor":"9d1e26e2a4c49c887133f0a88aba68ffd229bc989d303ace17f0746310042c44"}


def compose(base, boot, update, output):
    constrained()
    require((sha(base), sha(boot), sha(update)) == (BASE, BOOT, UPDATE), "Input digest mismatch")
    require(not output.exists() and boot.stat().st_size == BOOT_BYTES, "Invalid output or boot size")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder, zipfile.ZipFile(update) as archive:
        work = Path(folder)
        for name, digest in PARTITIONS.items():
            sparse = work / (name + ".img")
            with archive.open(sparse.name) as src, sparse.open("xb") as dst:
                shutil.copyfileobj(src, dst)
            convert(sparse, work / name)
            require((work/name).stat().st_size == RANGES[name][1] and sha(work/name) == digest, name)
        partial = output.with_suffix(".partial")
        raw = hashlib.sha256()
        with gzip.open(base,"rb") as src, partial.open("xb") as compressed:
            with gzip.GzipFile(fileobj=compressed, filename="", mode="wb", compresslevel=1, mtime=0) as dst:
                def emit(data):
                    raw.update(data)
                    dst.write(data)
                prefix = src.read(BOOT_OFFSET)
                require(len(prefix)==BOOT_OFFSET, "Short prefix")
                preserved_head = prefix[:1024**2]
                prefix += boot.read_bytes()
                prefix_sha = hashlib.sha256(prefix).hexdigest()
                emit(prefix)
                for name in PARTITIONS:
                    with (work/name).open("rb") as replacement:
                        while chunk := replacement.read(4<<20):
                            emit(chunk)
                src.seek(sum(RANGES[n][1] for n in ("prefix","system","vendor")))
                while chunk := src.read(4<<20):
                    emit(chunk)
                require(src.tell()==RAW_BYTES, "Unexpected card length")
        with gzip.open(partial,"rb") as src:
            check = stream_ranges(src)
        require(check["sha256"] == raw.hexdigest() and check["head"] == preserved_head, "Full readback mismatch")
        verify_gpt(check["head"], check["tail"])
        require(check["ranges"] == dict(PARTITIONS, prefix=prefix_sha,
            userdata="ed19b03943e11107004c8a4ee1be391920c8ad9769802cff53a9c0aac8e0f6f7",
            backup_gpt="ba9ba2c16fbb57653f2d5b221bb2f0c2ee698550f1d9dc33df30b5565d23c5dc"), "Partition verification failed")
        partial.rename(output)
        (output.parent/"SHA256SUMS").write_text(f"{sha(output)}  {output.name}\n")
        print("Verified full card:",output,flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("base","boot","update","output"):
        parser.add_argument(name,type=Path)
    args=parser.parse_args()
    compose(args.base,args.boot,args.update,args.output)
