"""Download just the publisher's four main-phone/annotation files per trial."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path, PurePosixPath
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import urlopen
import zipfile


PROJECT = "https://gitlab.citius.gal/api/v4/projects/1369/repository"
SUFFIXES = ("@main_ACC.csv", "@main_GYRO.csv", "@GT.csv", "@GTBinary.csv")


def fetch(url):
    for attempt in range(3):
        try:
            with urlopen(url, timeout=35) as response:
                return response.read()
        except (HTTPError, URLError, TimeoutError):
            if attempt == 2:
                raise
            time.sleep(attempt+1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--ref", default="master")
    parser.add_argument("--all-placements", action="store_true")
    parser.add_argument("--reuse", type=Path, help="Verified archive from an earlier fetch")
    args = parser.parse_args()
    commit = json.loads(fetch(f"{PROJECT}/commits/{quote(args.ref, safe='')}"))["id"]
    print(f"CiTIUS commit {commit}", flush=True)

    def tree(page):
        query = urlencode({"path": "DATA", "ref": commit, "recursive": "true",
                           "per_page": 100, "page": page})
        return json.loads(fetch(f"{PROJECT}/tree?{query}"))

    reusable = {}
    if args.reuse:
        with zipfile.ZipFile(args.reuse) as cache:
            meta = json.loads(cache.read("PUBLISHER.json"))
            reusable = {(name, blob_id): cache.read(name) for name, blob_id in meta["files"]}

    def blob(entry):
        name, blob_id = entry
        data = reusable.get(entry)
        if data is None:
            data = fetch(f"{PROJECT}/blobs/{blob_id}/raw")
        if not data or b"," not in data.split(b"\n", 1)[0]:
            raise ValueError(f"Expected publisher CSV: {name}")
        return name, data

    groups = {}
    with ThreadPoolExecutor(max_workers=8) as pool:
        for start in range(1, 201, 6):
            finished = False
            for page in pool.map(tree, range(start, start+6)):
                for item in page:
                    name = item["path"]
                    if item["type"] != "blob" or not name.endswith(SUFFIXES):
                        continue
                    parent = PurePosixPath(name).parent
                    if args.all_placements or "mobile_in_hand" in parent.parts:
                        groups.setdefault(parent, []).append((name, item["id"]))
                if len(page) < 100:
                    finished = True
            if finished:
                break
        else:
            raise ValueError("Publisher tree exceeded the pagination limit")
        if not groups or any(len(members) != len(SUFFIXES) for members in groups.values()):
            raise ValueError("Publisher download did not find complete trials")
        print(f"{len(groups)} complete trials; downloading CSV files", flush=True)
        args.archive.parent.mkdir(parents=True, exist_ok=True)
        partial = args.archive.with_suffix(".partial")
        paths = sorted(entry for members in groups.values() for entry in members)
        with zipfile.ZipFile(partial, "w") as archive:
            manifest = zipfile.ZipInfo("PUBLISHER.json", date_time=(2020, 1, 1, 0, 0, 0))
            archive.writestr(manifest, json.dumps({
                "project": PROJECT, "commit": commit, "all_placements": args.all_placements,
                "files": paths,
            }, indent=2))
            for index, (name, csv) in enumerate(pool.map(blob, paths), start=1):
                item = zipfile.ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0))
                item.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(item, csv, compresslevel=3)
                if index % 40 == 0 or index == len(paths):
                    print(f"{index}/{len(paths)} publisher files", flush=True)
        partial.replace(args.archive)


if __name__ == "__main__":
    main()
