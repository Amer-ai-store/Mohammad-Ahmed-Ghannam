#!/usr/bin/env python3
"""Jawafa Drive inventory verifier. Run only on an authorized private host.
Requires google-api-python-client, google-auth and Application Default
Credentials for an authorized read-only identity (for example, workload
identity federation). Share the Drive folder with that identity before running.
Never publish CSV contents, tokens or financial records to GitHub Pages.
"""
import csv, hashlib, io, json, os, sys
from collections import Counter

FOLDER = os.environ.get("JAWAFA_DRIVE_FOLDER", "1X9MuorGVaaAwolc25_MG4kgKQGPiWard")
SCOPES = ["https://www.googleapis.com/auth/drive.readonly"]
def client():
    import google.auth
    from googleapiclient.discovery import build

    creds, _ = google.auth.default(scopes=SCOPES)
    return build("drive", "v3", credentials=creds, cache_discovery=False)
def children(api, folder):
    token = None
    while True:
        result = api.files().list(
            q="'%s' in parents and trashed = false" % folder,
            fields="nextPageToken,files(id,name,mimeType,size)",
            pageSize=1000, pageToken=token,
            supportsAllDrives=True, includeItemsFromAllDrives=True).execute()
        yield from result.get("files", [])
        token = result.get("nextPageToken")
        if not token: break
def download(api, file_id):
    from googleapiclient.http import MediaIoBaseDownload

    request = api.files().get_media(fileId=file_id, supportsAllDrives=True)
    out = io.BytesIO()
    downloader = MediaIoBaseDownload(out, request)
    done = False
    while not done:
        _, done = downloader.next_chunk()
    return out.getvalue()
def rows(data):
    return list(csv.DictReader(io.StringIO(data.decode("utf-8-sig"))))
def duplicates(names):
    return sorted(name for name, count in Counter(names).items() if count > 1)


def verify_inventory(inv, manifest, drive_files, read_file):
    expected_names = [row["schema_name"] + "." + row["table_name"] + ".csv" for row in inv]
    manifest_names = [row["file"] for row in manifest]
    drive_names = [item["name"] for item in drive_files]
    expected = set(expected_names)
    hashes = {row["file"]: row["sha256"] for row in manifest}
    actual = set(drive_names)
    duplicate_names = {
        "inventory": duplicates(expected_names),
        "manifest": duplicates(manifest_names),
        "drive": duplicates(drive_names),
    }
    failures = []
    for item in drive_files:
        name = item["name"]
        if name not in expected or name not in hashes:
            failures.append({"file": name, "error": "unexpected_file"})
            continue
        if hashlib.sha256(read_file(item["id"])).hexdigest() != hashes[name].lower():
            failures.append({"file": name, "error": "sha256_mismatch"})
    return {
        "inventory_count": len(inv),
        "manifest_count": len(manifest),
        "drive_csv_count": len(drive_files),
        "missing_from_drive": sorted(expected - actual),
        "missing_from_manifest": sorted(expected - hashes.keys()),
        "extra_in_manifest": sorted(hashes.keys() - expected),
        "extra_in_drive": sorted(actual - expected),
        "duplicate_files": duplicate_names,
        "sha256_failures": failures,
        "verified": bool(expected and expected == hashes.keys() == actual
                         and not any(duplicate_names.values()) and not failures),
    }


def main():
    api = client()
    root = {x["name"]: x for x in children(api, FOLDER)}
    inv = rows(download(api, root["inventory_tables.csv"]["id"]))
    manifest = rows(download(api, root["manifest_sha256.csv"]["id"]))
    files = [x for x in children(api, root["data"]["id"]) if x["name"].lower().endswith(".csv")]
    result = verify_inventory(inv, manifest, files, lambda file_id: download(api, file_id))
    # Private host output only; do not copy this report into a public repository.
    print(json.dumps(result,ensure_ascii=False))
    if not result["verified"]: sys.exit(2)
if __name__=="__main__": main()
