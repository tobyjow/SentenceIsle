#!/usr/bin/env python3
"""Build the complete offline sentence deck from the pinned Word Atlas release."""
from argparse import ArgumentParser
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import tarfile
from tempfile import TemporaryDirectory

REV = "a921543afba6b9600030f85617ef0a11c6f4ac55"
ARCHIVE = f"https://codeload.github.com/designfuchen/word-atlas/tar.gz/{REV}"
CATALOG_SHA256 = "c892cccac179b3812693282b84f9f0c4653b224f302a111cd2f980e091c91ca5"
LICENSE_SHA256 = "88046514d7ccea55d7cd7c02ca493fcc5f6bf0a071068f985f24ea67698e51bc"
ROOT = Path(__file__).resolve().parents[1] / "Content"
LEVELS = ("A1", "A2", "B1", "B2", "C1", "C2")
TOPICS = {
    "daily": ("日常生活", "cup.and.saucer"),
    "education": ("学习与教育", "graduationcap"),
    "travel": ("旅行与交通", "tram"),
    "city": ("城市生活", "building.2"),
    "work": ("工作与职场", "briefcase"),
    "health": ("身体与健康", "cross.case"),
    "sport": ("运动与体育", "figure.run"),
    "emotion": ("情绪与感受", "heart"),
    "thinking": ("思考与观点", "lightbulb"),
    "society": ("社会与人际", "person.2"),
    "arts": ("艺术与创作", "paintpalette"),
    "history": ("历史", "clock"),
    "government": ("政府与公共事务", "building.columns"),
    "economy": ("经济与商业", "chart.bar"),
    "media": ("媒体与传播", "newspaper"),
    "technology": ("技术与应用", "cpu"),
    "science": ("科学与研究", "atom"),
    "nature": ("自然与生物", "tree"),
    "environment": ("环境与保护", "leaf"),
}


def catalogue(data):
    if sha256(data).hexdigest() != CATALOG_SHA256:
        raise ValueError("Catalogue is not the pinned Word Atlas JSON.")
    rows = json.loads(data)
    buckets = defaultdict(list)
    needed = {}
    focuses = set()
    for row in rows:
        key, level, topic, focus = row["id"], row["cefr"], row["topic"], row["w"]
        if not re.fullmatch(r"[a-z0-9]+(?:[-_][a-z0-9]+)*", key):
            raise ValueError(f"Bad Word Atlas media key: {key}")
        en, zh = (row["ex"][0][lang] for lang in ("en", "zh"))
        if level not in LEVELS or topic not in TOPICS or not en.strip() or not zh.strip():
            raise ValueError(f"Invalid level, topic, or example text for {key}")
        image_path = f"public/atlas/img/{key}.webp"
        if image_path in needed or focus.casefold() in focuses:
            raise ValueError(f"Duplicate Word Atlas entry: {key}")
        focuses.add(focus.casefold())
        needed[image_path] = f"{key}.webp"
        needed[f"public/atlas/audio/ex/{key}.mp3"] = f"{key}.mp3"
        buckets[level, topic].append(dict(id=f"atlas.{key}.ex1", key=key, en=en, zh=zh,
                                          level=level, focus=focus, topic=topic))
    if len(rows) != 7298:
        raise ValueError(f"Expected 7298 entries in the pinned release, got {len(rows)}")
    groups = []
    for level in LEVELS:
        for topic, (title, icon) in TOPICS.items():
            cards = buckets.get((level, topic))
            if cards:
                groups.append(dict(id=f"atlas-{level.lower()}-{topic}", title=f"{level} · {title}",
                                   icon=icon, cards=cards))
    return dict(revision=REV, track="word-atlas", groups=groups), needed


def valid_media(name, body):
    if len(body) < 512:
        return False
    if name.endswith(".webp"):
        return body[:4] == b"RIFF" and body[8:12] == b"WEBP"
    return body.startswith(b"ID3") or (body[0] == 0xFF and body[1] & 0xE0 == 0xE0)


def extract(archive, staged):
    media = staged / "Media"
    media.mkdir()
    remaining = {}
    deck = license_bytes = None
    count = size = 0
    prefix = f"word-atlas-{REV}/"
    with tarfile.open(archive, "r|gz") as tar:
        for entry in tar:
            if not entry.isfile() or not entry.name.startswith(prefix):
                continue
            path = entry.name.removeprefix(prefix)
            if path == "data/word-atlas.json":
                deck, remaining = catalogue(tar.extractfile(entry).read())
                continue
            if path == "CONTENT_LICENSE.md":
                license_bytes = tar.extractfile(entry).read()
                if sha256(license_bytes).hexdigest() != LICENSE_SHA256:
                    raise ValueError("Content license differs from the pinned version.")
                continue
            if path not in remaining:
                continue
            name = remaining.pop(path)
            payload = tar.extractfile(entry).read()
            if not valid_media(name, payload):
                raise ValueError(f"Invalid upstream media: {path}")
            (media / name).write_bytes(payload)
            count += 1
            size += len(payload)
    if deck is None or license_bytes is None or remaining:
        raise ValueError(f"Incomplete archive, missing {len(remaining)} media files: {list(remaining)[:10]}")
    (staged / "WORD_ATLAS_LICENSE.md").write_bytes(license_bytes)
    (staged / "deck.json").write_text(json.dumps(deck, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Validated 7298 entries, {len(deck['groups'])} groups and {count} original media files ({size} bytes).")


def install_archive(root, archive):
    root.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix=".atlas-", dir=root.parent) as working:
        working = Path(working)
        if not archive:
            archive = working / "archive.tar.gz"
            subprocess.run(["curl", "-fL", "--retry", "2", "--max-time", "700", ARCHIVE,
                            "-o", str(archive)], check=True)
        staged = working / "Content"
        staged.mkdir()
        extract(archive, staged)
        # Preserve the caller's previous bundle until the new bundle is ready.
        previous = working / "previous"
        if root.exists():
            root.rename(previous)
        try:
            staged.rename(root)
        except OSError:
            if previous.exists():
                previous.rename(root)
            raise


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT, help="destination content directory")
    parser.add_argument("--archive", type=Path, help="reuse the pinned Word Atlas tar.gz")
    args = parser.parse_args()
    install_archive(args.output.resolve(), args.archive)
