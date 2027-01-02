"""Merge managed settings while Jellyfin is stopped, in its data directory."""

import json
import sys
import xml.etree.ElementTree as ET
from datetime import datetime
from pathlib import Path


def replace(path: Path, data: bytes) -> None:
    if path.exists() and path.read_bytes() == data:
        return
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)


def configure(path: Path, tag: str, **settings: object) -> None:
    root = ET.parse(path).getroot() if path.exists() else ET.Element(tag)
    if root.tag != tag:
        raise ValueError(f"Unexpected root in {path}: {root.tag}")
    for key, value in settings.items():
        node = root
        for name in key.split("__"):
            child = node.find(name)
            node = ET.SubElement(node, name) if child is None else child
        if isinstance(value, list):
            node.clear()
            for item in value:
                ET.SubElement(node, "int" if isinstance(item, int) else "string").text = str(item)
        else:
            node.text = str(value).lower() if isinstance(value, bool) else str(value)
    ET.indent(root)
    replace(path, ET.tostring(root, encoding="utf-8", xml_declaration=True))


def set_sources(path: Path, item_type: str, sources: list[str]) -> None:
    root = ET.parse(path).getroot()
    for options in root.iterfind("TypeOptions/TypeOptions"):
        if options.findtext("Type") != item_type:
            continue
        for tag in ("MetadataFetchers", "MetadataFetcherOrder"):
            node = options.find(tag)
            if node is None:
                node = ET.SubElement(options, tag)
            node.clear()
            for source in sources:
                ET.SubElement(node, "string").text = source
    ET.indent(root)
    replace(path, ET.tostring(root, encoding="utf-8", xml_declaration=True))


def disable_for_people(path: Path, source: str) -> None:
    root = ET.parse(path).getroot()
    types = root.find("MetadataOptions")
    # Jellyfin writes its defaults here on the first run; a list we create would replace them.
    if types is None:
        return
    person = next((entry for entry in types if entry.findtext("ItemType") == "Person"), None)
    if person is None:
        person = ET.SubElement(types, "MetadataOptions")
        ET.SubElement(person, "ItemType").text = "Person"
    for tag in ("DisabledMetadataFetchers", "DisabledImageFetchers"):
        node = person.find(tag)
        if node is None:
            node = ET.SubElement(person, tag)
        if all(item.text != source for item in node):
            ET.SubElement(node, "string").text = source
    ET.indent(root)
    replace(path, ET.tostring(root, encoding="utf-8", xml_declaration=True))


config = Path("config")
playback = json.loads(sys.argv[1])
transcoding = playback["transcoding"]
decode = transcoding["hardwareDecodingCodecs"]
encode = transcoding["hardwareEncodingCodecs"]
configure(
    config / "encoding.xml",
    "EncodingOptions",
    HardwareAccelerationType=playback["hardwareAcceleration"]["type"],
    EnableHardwareEncoding=transcoding["enableHardwareEncoding"],
    EnableEnhancedNvdecDecoder=True,
    HardwareDecodingCodecs=[codec for codec, enabled in decode.items() if enabled],
    EnableDecodingColorDepth10Hevc=False,
    EnableDecodingColorDepth10Vp9=False,
    AllowHevcEncoding=encode["hevc"],
    AllowAv1Encoding=encode["av1"],
    EnableTonemapping=transcoding["enableToneMapping"],
    EnableThrottling=transcoding["throttleTranscoding"],
    ThrottleDelaySeconds=180,
    EnableSegmentDeletion=transcoding["deleteSegments"],
    SegmentKeepSeconds=720,
)
configure(
    config / "network.xml",
    "NetworkConfiguration",
    LocalNetworkAddresses=["127.0.0.1"],
    KnownProxies=["127.0.0.1"],
    AutoDiscovery=False,
)
configure(
    config / "system.xml",
    "ServerConfiguration",
    EnableMetrics=True,
    TrickplayOptions__Interval=10000,
    TrickplayOptions__WidthResolutions=[320],
    TrickplayOptions__ProcessThreads=1,
    # Decoding every frame for one image per 10 s held the backfill to 2–4 movies a night.
    # Keyframes only: same image count at ~1/50 the CPU; the GTX 970's NVDEC rejects these files anyway.
    TrickplayOptions__EnableKeyFrameOnlyExtraction=True,
)
# People belong to no library, so an installed source is on for them by default. TheTVDB looks
# cast and crew up by name, takes the first hit and can rename them to someone else.
disable_for_people(config / "system.xml", "TheTVDB")

# Jellyfin 12's RefreshTrickplayImages task: 03:00–06:00 local, not an
# unbounded initial scan. Task filenames are GUIDs derived from the .NET type.
task = Path("ScheduledTasks/64f5f44c-d30d-c273-cb98-90205473bbcc.js")
trigger = config / task
trigger.parent.mkdir(exist_ok=True)
three_hours = 3 * 3600 * 10_000_000
schedule = [{"Type": "DailyTrigger", "TimeOfDayTicks": three_hours, "MaxRuntimeTicks": three_hours}]
replace(trigger, json.dumps(schedule).encode())

# Stage the backfill without bouncing active streams. On the first normal
# restart after a completed movie pass, include the much larger Shows library.
history = Path("data") / task
movies_done = False
if history.exists():
    run = json.loads(history.read_bytes())
    movies_done = (
        run["Status"] == "Completed"
        and datetime.fromisoformat(run["StartTimeUtc"]).timestamp() >= trigger.stat().st_mtime
    )

for library in ("Movies", "Shows", "Music"):
    options = Path("root/default") / library / "options.xml"
    if not options.exists():
        continue
    settings = {"SaveSubtitlesWithMedia": False}
    if library != "Music":
        settings.update(
            SaveTrickplayWithMedia=False,
            ExtractTrickplayImagesDuringLibraryScan=False,
            # 0 never asks again: new episodes keep their release-day placeholder title and no description.
            AutomaticRefreshIntervalDays=90,
        )
        if library == "Movies" or movies_done:
            settings["EnableTrickplayImageExtraction"] = True
    configure(options, "LibraryOptions", **settings)
    if library == "Shows":
        # The first source with a title wins. TheTVDB before TMDb would retitle every show; after OMDb it
        # would leave the titles OMDb gets wrong, such as Kitchen Nightmares from season 7.
        set_sources(options, "Episode", ["TheMovieDb", "TheTVDB", "The Open Movie Database"])
