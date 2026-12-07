#!/usr/bin/env python3
"""Build a public, read-only KM discovery catalog from Spotify playlist metadata.

Credentials are read only from GitHub Actions secrets. They are never written to
the generated catalog or exposed to the Android application.
"""
import base64
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

OUTPUT = Path("data/spotify_discovery.json")
PLAYLISTS = [
    # Coleção escolhida pelo utilizador: aparece em "As minhas playlists".
    # São playlists públicas/editoriais; não é necessário iniciar sessão numa conta Spotify.
    {"id": "37i9dQZEVXbMDoHDwVN2tF", "title": "Top 50 Portugal", "group": "As minhas playlists"},
    {"id": "37i9dQZF1DX4JAvHpjipBk", "title": "Playlist pessoal 2", "group": "As minhas playlists"},
    {"id": "37i9dQZF1DX3rxVfibe1L0", "title": "Playlist pessoal 3", "group": "As minhas playlists"},
    {"id": "37i9dQZF1DXcBWIGoYBM5M", "title": "Today's Top Hits", "group": "As minhas playlists"},
    {"id": "37i9dQZF1DX4UtSsGT1Sbe", "title": "Playlist pessoal 5", "group": "As minhas playlists"},
    {"id": "37i9dQZF1DXbTxeAdrVG2l", "title": "Playlist pessoal 6", "group": "As minhas playlists"},
    # Descoberta global e géneros continuam separados da coleção escolhida.
    {"id": "37i9dQZEVXbMDoJ6NfvGwv", "title": "Top 50 Global", "group": "Tops globais"},
    {"id": "37i9dQZEVXbL0B1vYAWMGZ", "title": "New Music Friday Global", "group": "Novidades"},
    {"id": "37i9dQZEVXbJvE5z2jvfL5", "title": "Pop Rising", "group": "Novidades"},
    {"id": "37i9dQZF1DX0XUsuxWHRQd", "title": "RapCaviar", "group": "Géneros"},
    {"id": "37i9dQZF1DWXRqgorJj26U", "title": "Rock Classics", "group": "Géneros"},
    {"id": "37i9dQZEVXb5kWg26uEXxM", "title": "All Out 80s", "group": "Décadas"},
    {"id": "37i9dQZEVXbFYvEboA15kg", "title": "All Out 90s", "group": "Décadas"},
    {"id": "37i9dQZEVXb32G21cTebk9", "title": "All Out 2000s", "group": "Décadas"},
    # Outras playlists portuguesas ficam numa prateleira regional discreta.
    {"id": "37i9dQZEVXbLwppwKkMm0v", "title": "Hot Hits Portugal", "group": "Portugal"},
    {"id": "37i9dQZEVXbKj23U1GFbEG", "title": "Viral 50 Portugal", "group": "Portugal"},
]

def request_json(url, headers=None, data=None):
    req = urllib.request.Request(url, headers=headers or {}, data=data)
    with urllib.request.urlopen(req, timeout=25) as response:
        return json.loads(response.read().decode("utf-8"))

def spotify_token(client_id, client_secret):
    raw = f"{client_id}:{client_secret}".encode()
    auth = base64.b64encode(raw).decode()
    body = urllib.parse.urlencode({"grant_type": "client_credentials"}).encode()
    result = request_json(
        "https://accounts.spotify.com/api/token",
        {"Authorization": f"Basic {auth}", "Content-Type": "application/x-www-form-urlencoded"},
        body,
    )
    token = result.get("access_token")
    if not token:
        raise RuntimeError("Spotify did not return an access token")
    return token

def fetch_playlist(playlist, token):
    headers = {"Authorization": f"Bearer {token}"}
    playlist_id = playlist["id"]
    meta = request_json(
        f"https://api.spotify.com/v1/playlists/{playlist_id}?fields=id,name,description,images,external_urls",
        headers,
    )
    tracks, offset = [], 0
    while offset < 50:
        limit = min(50, 50 - offset)
        query = urllib.parse.urlencode({
            "limit": limit,
            "offset": offset,
            "fields": "items(track(name,artists(name),album(images(url)),duration_ms,external_urls(spotify),uri)),next,total",
        })
        page = request_json(
            f"https://api.spotify.com/v1/playlists/{playlist_id}/tracks?{query}",
            headers,
        )
        items = page.get("items") or []
        if not items:
            break
        for item in items:
            track = (item or {}).get("track")
            if not isinstance(track, dict) or not track.get("name"):
                continue
            artists = track.get("artists") or []
            album = track.get("album") or {}
            images = album.get("images") or []
            external = track.get("external_urls") or {}
            tracks.append({
                "title": str(track.get("name") or "").strip(),
                "artist": ", ".join(str(a.get("name", "")).strip() for a in artists if isinstance(a, dict) and a.get("name")),
                "coverUrl": next((im.get("url") for im in images if isinstance(im, dict) and im.get("url")), ""),
                "durationMs": int(track.get("duration_ms") or 0),
                "spotifyUrl": external.get("spotify", ""),
                "spotifyUri": track.get("uri", ""),
            })
        offset += len(items)
        if not page.get("next") or offset >= 50:
            break
    images = meta.get("images") or []
    return {
        "id": playlist_id,
        "title": meta.get("name") or playlist["title"],
        "group": playlist["group"],
        "description": meta.get("description") or "",
        "coverUrl": next((im.get("url") for im in images if isinstance(im, dict) and im.get("url")), ""),
        "spotifyUrl": (meta.get("external_urls") or {}).get("spotify", f"https://open.spotify.com/playlist/{playlist_id}"),
        "tracks": tracks,
    }

def fetch_new_releases(token):
    headers = {"Authorization": f"Bearer {token}"}
    query = urllib.parse.urlencode({"country": "US", "limit": 20})
    data = request_json(
        f"https://api.spotify.com/v1/browse/new-releases?{query}",
        headers,
    )
    albums = ((data.get("albums") or {}).get("items") or [])
    releases = []
    for album in albums:
        if not isinstance(album, dict) or not album.get("id"):
            continue
        artists = album.get("artists") or []
        images = album.get("images") or []
        external = album.get("external_urls") or {}
        releases.append({
            "id": album["id"],
            "title": str(album.get("name") or "").strip(),
            "artist": ", ".join(
                str(item.get("name", "")).strip()
                for item in artists
                if isinstance(item, dict) and item.get("name")
            ),
            "coverUrl": next(
                (image.get("url") for image in images
                 if isinstance(image, dict) and image.get("url")), ""
            ),
            "releaseDate": album.get("release_date", ""),
            "albumType": album.get("album_type", "album"),
            "spotifyUrl": external.get("spotify", ""),
        })
    return releases

def main():
    client_id = os.environ.get("SPOTIFY_CLIENT_ID", "").strip()
    client_secret = os.environ.get("SPOTIFY_CLIENT_SECRET", "").strip()
    if not client_id or not client_secret:
        message = "Spotify secrets are not configured; preserving the existing catalog."
        if os.environ.get("SPOTIFY_REQUIRE_CREDENTIALS") == "1":
            print(message, file=sys.stderr)
            return 2
        print(message)
        return 0
    token = spotify_token(client_id, client_secret)
    sections, errors = [], []
    try:
        new_releases = fetch_new_releases(token)
    except Exception as exc:
        new_releases = []
        errors.append(f"Novos lançamentos: {type(exc).__name__}: {exc}")
    for playlist in PLAYLISTS:
        try:
            section = fetch_playlist(playlist, token)
            if section["tracks"]:
                sections.append(section)
            else:
                errors.append(f'{playlist["title"]}: no tracks returned')
        except Exception as exc:
            errors.append(f'{playlist["title"]}: {type(exc).__name__}: {exc}')
    if not sections and not new_releases:
        print("No Spotify playlist or new release could be fetched; preserving the existing catalog.")
        for error in errors:
            print(error)
        return 1
    payload = {
        "provider": "Spotify",
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "status": "partial" if errors else "ok",
        "sections": sections,
        "newReleases": new_releases,
        "errors": errors,
    }
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Saved {len(sections)} Spotify playlists and {sum(len(s['tracks']) for s in sections)} tracks.")
    for error in errors:
        print(error)
    return 0

if __name__ == "__main__":
    sys.exit(main())
