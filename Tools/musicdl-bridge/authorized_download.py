"""Revalidate official download permission before using musicdl's save interface."""
import json
import re
import shutil
from pathlib import Path
from urllib.parse import urlencode, urlsplit
from urllib.request import Request, build_opener, HTTPRedirectHandler

MAX_AUDIO = 150 * 1024 * 1024
EXTENSIONS = {"mp3", "flac", "m4a", "aac", "wav", "aiff", "aif", "caf", "alac", "mp4"}
SOURCES = {"WikimediaCommonsMusicClient", "JamendoMusicClient"}


class PermissionDenied(ValueError):
    pass


def allowed_url(url, source, audio=False):
    try:
        u = urlsplit(url)
        if u.scheme != "https" or u.username is not None or u.password is not None or u.port not in (None, 443):
            return False
        host = u.hostname or ""
        if source == "WikimediaCommonsMusicClient":
            return host == ("upload.wikimedia.org" if audio else "commons.wikimedia.org")
        if source == "JamendoMusicClient":
            return (host == "storage.jamendo.com" or host.endswith(".storage.jamendo.com")) if audio else host == "api.jamendo.com"
    except (ValueError, TypeError):
        pass
    return False


class CheckedRedirect(HTTPRedirectHandler):
    def __init__(self, source, audio):
        self.source, self.audio = source, audio

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not allowed_url(newurl, self.source, self.audio):
            raise PermissionDenied("Redirect not allowed")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url, source, limit, audio=False):
    if not allowed_url(url, source, audio):
        raise PermissionDenied("URL not allowed")
    opener = build_opener(CheckedRedirect(source, audio))
    with opener.open(Request(url, headers={"User-Agent": "CodaLocal/1.0 (https://github.com/caption-dylan/Coda)"}), timeout=25) as response:
        if response.status != 200 or not allowed_url(response.geturl(), source, audio):
            raise PermissionDenied("Invalid response")
        if audio and response.headers.get_content_type() not in {"application/octet-stream", "application/ogg"} and not response.headers.get_content_type().startswith("audio/"):
            raise PermissionDenied("Not audio")
        data = response.read(limit + 1)
        if not data or len(data) > limit:
            raise PermissionDenied("File too large or empty")
        length = response.headers.get("Content-Length")
        if length and int(length) != len(data):
            raise PermissionDenied("Incomplete response")
        return data


def official_metadata(source, provider_id, client_id="", lossless=False):
    if source not in SOURCES or not re.fullmatch(r"[0-9]{1,20}", provider_id):
        raise PermissionDenied("Unsupported source or track ID")
    if source == "WikimediaCommonsMusicClient":
        query = urlencode({"action": "query", "pageids": provider_id, "prop": "imageinfo",
                           "iiprop": "url|size|mime|extmetadata", "format": "json", "formatversion": 2})
        body = json.loads(fetch("https://commons.wikimedia.org/w/api.php?" + query, source, 8_000_000))
        page = body["query"]["pages"][0]
        info = page["imageinfo"][0]
        if str(page["pageid"]) != provider_id or not info["mime"].startswith("audio/") or not 0 < info["size"] <= MAX_AUDIO:
            raise PermissionDenied("Invalid audio")
        meta = info.get("extmetadata", {})
        def value(key):
            return str(meta.get(key, {}).get("value", ""))
        license_name = value("LicenseShortName").strip()
        if not re.fullmatch(r"(public domain|cc0(?: 1\.0)?|cc by(?:-sa)?(?: [0-9]+(?:\.[0-9]+)?(?: [a-z]+)?)?)", license_name, re.I):
            raise PermissionDenied("No supported open license")
        audio = info["url"]
        ext = Path(urlsplit(audio).path).suffix.lower().lstrip(".")
        return {"audio": audio, "ext": ext, "license": license_name,
                "page": "https://commons.wikimedia.org/?curid=" + provider_id,
                "title": value("ObjectName") or page["title"].removeprefix("File:"),
                "artist": value("Artist"), "album": "Wikimedia Commons", "size": info["size"]}
    if not client_id or len(client_id) > 128:
        raise PermissionDenied("Jamendo Client ID required")
    query = urlencode({"client_id": client_id, "id": provider_id, "format": "json",
                       "audiodlformat": "flac" if lossless else "mp32"})
    body = json.loads(fetch("https://api.jamendo.com/v3.0/tracks/?" + query, source, 8_000_000))
    track = body["results"][0]
    license_name = track.get("license_ccurl", "")
    license_url = urlsplit(license_name)
    if (body["headers"]["status"] != "success" or str(track["id"]) != provider_id
            or track.get("audiodownload_allowed") is not True
            or license_url.hostname != "creativecommons.org" or license_url.scheme not in {"http", "https"}
            or not re.fullmatch(r"/(?:licenses/(?:by|by-sa|by-nd|by-nc|by-nc-sa|by-nc-nd)|publicdomain/(?:zero|mark))/[0-9.]+/?", license_url.path)):
        raise PermissionDenied("No authorized download")
    return {"audio": track["audiodownload"], "ext": "flac" if lossless else "mp3",
            "license": license_name, "page": "https://www.jamendo.com/track/" + provider_id,
            "title": track["name"], "artist": track.get("artist_name", ""), "album": track.get("album_name", "")}


def download_authorized(request, output_path, directory):
    from musicdl.musicdl import MusicClient
    from musicdl.modules import SongInfo
    source, provider_id = request["source"], request["provider_id"]
    meta = official_metadata(source, provider_id, request.get("client_id", ""), request.get("lossless", False))
    ext = meta["ext"]
    if ext not in EXTENSIONS:
        raise PermissionDenied("Unsupported audio format")
    # The original upstream HTTP implementation can retry with TLS verification
    # disabled. Fetch only the official authorized URL with strict TLS and a byte
    # limit, then pass verified bytes to the public musicdl download interface.
    audio = fetch(meta["audio"], source, MAX_AUDIO, audio=True)
    if meta.get("size") is not None and len(audio) != meta["size"]:
        raise PermissionDenied("Audio size mismatch")
    target = Path(directory) / ("audio." + ext)
    song = SongInfo(source=source, identifier=provider_id, song_name=str(meta.get("title") or "audio")[:400],
                    singers=str(meta.get("artist") or "")[:400], album=str(meta.get("album") or "")[:400], ext=ext, downloaded_contents=audio,
                    protocol="HTTP", work_dir=directory, _save_path=str(target))
    client = MusicClient(music_sources=[source], init_music_clients_cfg={
        source: {"work_dir": directory, "max_retries": 1, "auto_set_proxies": False, "disable_print": True}},
        clients_threadings={source: 1})
    downloaded = client.download([song])
    if not downloaded or not target.is_file() or target.is_symlink() or not 0 < target.stat().st_size <= MAX_AUDIO:
        raise RuntimeError("musicdl did not produce a valid audio file")
    final = Path(output_path).parent / ("audio." + ext)
    shutil.copyfile(target, final)
    return {"ext": ext, "license": meta["license"], "page": meta["page"]}
