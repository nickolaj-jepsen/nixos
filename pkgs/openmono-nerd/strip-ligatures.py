"""Drop every ligature feature from the fonts given, in place.

Removing the features from GSUB, rather than switching them off per app,
reaches the apps that cannot switch them off, such as Electron ones.
"""

import sys

import fontTools.subset  # noqa: F401  adds the subset_* and prune_* methods to GSUB
from fontTools.ttLib import TTFont

LIGATURES = {"liga", "clig", "calt", "dlig", "hlig"}


def is_ligature(tag: str) -> bool:
    # Iosevka-style per-language ligation sets (CLIK, HSKL, JSPT, ...) are all
    # upper case; NWID and WWID are the only upper-case tags that are widths.
    return tag in LIGATURES or (tag.isupper() and tag not in {"NWID", "WWID"})


for path in sys.argv[1:]:
    font = TTFont(path)
    gsub = font["GSUB"]
    tags = {r.FeatureTag for r in gsub.table.FeatureList.FeatureRecord}
    dropped = sorted(t for t in tags if is_ligature(t))
    if "calt" not in dropped:
        sys.exit(f"{path}: no calt feature; check what carries the ligatures now")
    gsub.subset_feature_tags(tags.difference(dropped))  # ty: ignore[missing-attribute]
    gsub.prune_lookups()  # ty: ignore[missing-attribute]
    font.save(path)
    print(f"{path}: dropped {' '.join(dropped)}")
