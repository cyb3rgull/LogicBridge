"""Prepare a separate Quickstart project with Logic's native master slider."""
import argparse
import plistlib
import shutil
from pathlib import Path


def select_master(buttons):
    # The meter modifier (53) changes the enabled master item (30) into a meter.
    if 30 not in buttons or buttons.count(53) != 1:
        raise ValueError("Expected a visible Output Meter in the Quickstart layout")
    return [v for v in buttons if v != 53]


def prepare(source, target):
    source, target = source.resolve(strict=True), target.resolve()
    if target.exists() or target.is_relative_to(source):
        raise ValueError("Choose a new project outside the source project")
    if any(p.is_symlink() or p.is_junction() for p in source.rglob('*')):
        raise ValueError("Only self-contained Quickstart copies are supported")
    folder = Path("Alternatives/000")
    plain = folder / "DisplayState.plist"
    archive = folder / "DisplayStateArchive"
    state = plistlib.loads((source / plain).read_bytes())
    data = plistlib.loads((source / archive).read_bytes())
    objects = data["$objects"]
    key = "CLgTransportBtnsModus"
    layout = state["screensetDictArray"][0]["layoutDictArray"][0]["docwWindowState"]["transportLayoutDict"]
    matches = []
    for obj in objects:
        if isinstance(obj, dict) and "NS.keys" in obj:
            for k, v in zip(obj["NS.keys"], obj["NS.objects"], strict=True):
                if objects[k.data] == key:
                    matches.append(objects[v.data])
    if len(matches) != 1:
        raise ValueError("Expected one archived transport layout")
    refs = matches[0]["NS.objects"]
    if [objects[r.data] for r in refs] != layout[key]:
        raise ValueError("Inconsistent display state")
    layout[key] = select_master(layout[key])
    # Keep every UID stable. Other controls can share the same NSNumber.
    matches[0]["NS.objects"] = [r for r in refs if objects[r.data] != 53]
    updates = {p: plistlib.dumps(obj, fmt=plistlib.FMT_BINARY, sort_keys=False)
               for p, obj in ((plain, state), (archive, data))}
    shutil.copytree(source, target)
    for path, content in updates.items():
        (target / path).write_bytes(content)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    prepare(args.source, args.target)
